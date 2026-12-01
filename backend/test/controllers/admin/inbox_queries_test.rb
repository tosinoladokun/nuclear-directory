require "test_helper"

# #1008: Today ran about 2,500 queries a load in production, one batch of
# lookups per waiting claim; quick clicks through decisions, each redirecting
# back to it, ran the server out of memory. Its queries must not grow with the
# number of claims, and a decision clicked on the page returns only the row to
# remove.
class Admin::InboxQueriesTest < ActionDispatch::IntegrationTest
  # Today with its nav, as loaded with today's volume: well under the old per-claim cost.
  MAX_QUERIES = 120

  setup do
    sign_in_as users(:admin)
    @page = Source.create!(url: "https://www.nrc.gov/test/queries.html", source_kind: "dummy", crawl_status: "ok", content_sha256: "sha", content_text: "q")
    # An earlier batch from this source, so these claims aren't its first batch (Data Quality's to read first, Copilot).
    first = CrawlRun.create!(source_kind: "dummy", stage: "crawl", status: "succeeded", started_at: 2.days.ago)
    Candidate.create!(source: @page, crawl_run: first, kind: "organization", payload: { "name" => "x" }, quote: "q", status: "rejected")
    @run = CrawlRun.create!(source_kind: "dummy", stage: "crawl", status: "succeeded", started_at: 1.day.ago)
  end

  # Per company: its Create, a role, Data Quality's approve and a checked website claim riding with it;
  # and a change on a published company.
  def add_companies(count, from:)
    count.times do |i|
      n = from + i
      company = give_sourced_role(Organization.create!(name: "Queries Fission #{n}", verification_status: "pending"))
      create = claim(company, { "name" => company.name }, proposed_subject: true)
      site = claim(company, { "name" => company.name, "website" => "https://fission#{n}.example" })
      DataQuality::Recommendations.record("#{create.id} approve: on the NRC page\n#{site.id} approve: its own site", by: "human:dq")
      DqAction.create!(candidate: create, action: "new", reason: "r", before: {}, created: [], by: DataQuality::Matching::BY)
      # A field from its own page riding with the Create (#760; Copilot: their sources were read per row).
      field_page = Source.create!(url: "https://fission#{n}.example/about", source_kind: "dummy", crawl_status: "ok", content_sha256: "f", content_text: "Austin")
      field = Candidate.create!(source: field_page, crawl_run: @run, kind: "organization", quote: "Austin", status: "needs_review", subject_type: "Organization",
        subject_id: company.id, payload: { "name" => company.name, "field_of" => create.id, "hq_city" => "Austin" })
      DataQuality::Recommendations.record("#{field.id} approve: its about page", by: "human:dq")
      # Published two days ago: today's would use up the day's Creates (OwnerInbox::CREATES_A_DAY), leaving no rows to show.
      published = travel_to(2.days.ago) { Organization.create!(name: "Queries Utility #{n}", hq_city: "Bethesda", verification_status: "verified", verified_by: "human:tosin") }
      published.aliases.create!(alias: published.name)
      claim(published, { "name" => published.name, "hq_city" => "Rockville" })
      # Its website restated, with its derived domain (Copilot).
      published.update_columns(website: "https://utility#{n}.example", domain: "utility#{n}.example")
      claim(published, { "name" => published.name, "website" => "https://utility#{n}.example" })
      # A link between them, and a lead Tosin added that found the new company (Copilot).
      link = Relationship.create!(from_organization: published, to_organization: company, relationship_type: "invests_in", verification_status: "pending")
      Candidate.create!(source: @page, crawl_run: @run, kind: "relationship", quote: "q", status: "matched", subject_type: "Relationship", subject_id: link.id,
        payload: { "from_organization" => { "name" => published.name }, "to_organization" => { "name" => company.name }, "relationship_type" => "invests_in" },
        ai_recommendation: "recommend_publish", ai_source_sha256: "sha")
      # Another name for the published company (Copilot), and EIA's enrichment of a published unit with its plant ID.
      # Data Quality's name proposal for it, still open now it's published (Copilot).
      proposal = claim(published, { "name" => "Queries Power #{n}", DataQuality::DirectoryClient::REPLACES => published.name })
      DqAction.create!(candidate: proposal, action: "propose_fields", target_type: "Organization", target_id: published.id, reason: "r", before: {}, created: [], by: DataQuality::Matching::BY)
      # Settled by Data Quality as the same company with its name kept: Tosin's change to decide (Copilot).
      alias_claim = claim(published, { "name" => "QU #{n}" })
      DqAction.create!(candidate: alias_claim, action: "same_as", target_type: "Organization", target_id: published.id, reason: "r", before: {}, created: [], by: DataQuality::Matching::BY)
      # The site it would join, by that plant ID (Copilot: the change names it).
      unit, = travel_to(2.days.ago) do
        [ Facility.create!(name: "Queries Unit #{n}", nrc_docket: "0500#{format('%04d', n)}", verification_status: "verified", verified_by: "human:tosin"),
          Facility.create!(name: "Queries Site #{n}", eia_plant_id: "9#{n}", verification_status: "verified", verified_by: "human:tosin") ]
      end
      Candidate.create!(source: @page, crawl_run: @run, kind: "facility", quote: "q", status: "matched", subject_type: "Facility", subject_id: unit.id,
        payload: { "name" => unit.name, DataQuality::DirectoryClient::ENRICHMENT_KEY => { "eia_plant_id" => "9#{n}" } }, ai_recommendation: "recommend_publish", ai_source_sha256: "sha")
      Lead.create!(kind: "company", name: company.name, normalized_name: Lead.normalize(company.name), status: "added", candidate: create,
        first_seen_on: Date.current, last_seen_on: Date.current,
        sources: [ { "label" => CompanySuggestion::LABEL, "first" => Date.current.iso8601, "last" => Date.current.iso8601, "times" => 1 } ])
    end
  end

  def claim(company, payload, **options)
    Candidate.create!(source: @page, crawl_run: @run, kind: "organization", payload:, quote: "q", status: "matched",
      subject_type: "Organization", subject_id: company.id, ai_recommendation: "recommend_publish", ai_source_sha256: "sha", **options)
  end

  # Queries a page load makes, counted by where in the app they come from, so a failure names the call that grew.
  def queries_for(path)
    @sites = Hash.new(0)
    counter = lambda do |*, payload|
      next if payload[:name] == "SCHEMA" || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|SAVEPOINT|RELEASE|ROLLBACK)/)

      @sites[caller.grep(%r{/app/}).first(3).map { |line| line[%r{app/[^:]+:\d+}] }.join(" < ")] += 1
    end
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get path }
    assert_response :success
    @sites.values.sum
  end

  # The call sites that ran more queries in the later load: what to fix when a growth test fails.
  def grew(before, after) = after.filter_map { |site, n| "#{n - before[site]} more at #{site}" if n > before[site] }.join("; ")

  def queries_for_inbox = queries_for(admin_inbox_path)

  test "Today's queries don't grow with the claims waiting, and stay under the cap" do
    add_companies(3, from: 0)
    few = queries_for_inbox
    before = @sites
    add_companies(12, from: 3)
    many = queries_for_inbox

    assert_operator many, :<=, few + 5, "#{few} queries with 3 companies, #{many} with 15: a lookup per claim again. #{grew(before, @sites)}"
    assert_operator many, :<=, MAX_QUERIES
  end

  # 1 Dec: Today was killed out of memory in production, holding every waiting claim's page text (Infra).
  # Their pages are read without it; a page's text is read only where a row checks its quote, never in bulk.
  test "Today never reads the waiting claims' page text together" do
    add_companies(15, from: 0)
    sql = []
    ActiveSupport::Notifications.subscribed(->(*, payload) { sql << payload[:sql] }, "sql.active_record") { get admin_inbox_path }
    assert_response :success

    full = sql.grep(/SELECT "sources"\.\*/)
    assert_empty full, "a page's full row, text included, was read: #{full.first}"
    texts = sql.grep(/FROM "sources"/).grep(/"content_text"/)
    assert_operator texts.size, :<=, 3, "page text read one page at a time: #{texts.first(2)}"
  end

  # Recently decided names each created company by its name now (#1025): read in one query, not one per row.
  test "Recently decided's queries don't grow with the companies created" do
    created = lambda do |range|
      range.each do |n|
        company = Organization.create!(name: "Queries Created #{n}", verification_status: "verified", verified_by: "human:tosin")
        claim(company, { "name" => "Queries Crawled #{n}" }, proposed_subject: true, status: "merged", reviewed_by: "human:tosin", reviewed_at: 1.hour.ago)
      end
    end
    created.call(0...3)
    few = queries_for_inbox
    before = @sites
    created.call(3...15)
    many = queries_for_inbox

    assert_operator many, :<=, few + 2, "#{few} queries with 3 created, #{many} with 15. #{grew(before, @sites)}"
    assert_select "li.nd-inbox__recent", /Created Queries Created 14/
  end

  # Every admin page's nav counts Today's waiting facts: on 27 Nov a news item took 1,861 queries for it (Infra).
  test "another admin page's nav count of Today doesn't grow with the claims either (a news item)" do
    item = NewsItem.create!(url: "https://example.org/news/queries", title: "Vogtle exemption", headline: "Vogtle exemption", publisher: "NRC",
      published_on: Date.new(2026, 11, 18), verification_status: "verified", verified_by: "human:tosin", verified_at: Time.current)
    add_companies(3, from: 0)
    few = queries_for(admin_news_item_path(id: item.id))
    before = @sites
    add_companies(12, from: 3)
    many = queries_for(admin_news_item_path(id: item.id))

    assert_operator many, :<=, few + 5, "#{few} queries with 3 companies, #{many} with 15. #{grew(before, @sites)}"
    assert_operator many, :<=, MAX_QUERIES
  end

  test "a claim with a malformed payload doesn't break Today or another admin page's nav (Copilot)" do
    add_companies(1, from: 0)
    unit = Facility.create!(name: "Odd Unit", nrc_docket: "05009999", verification_status: "verified", verified_by: "human:tosin")
    Candidate.create!(source: @page, crawl_run: @run, kind: "facility", quote: "q", status: "matched", subject_type: "Facility", subject_id: unit.id,
      payload: { "name" => unit.name, DataQuality::DirectoryClient::ENRICHMENT_KEY => "not a hash" }, ai_recommendation: "recommend_publish", ai_source_sha256: "sha")
    company = Organization.find_by!(name: "Queries Utility 0")
    claim(company, { "name" => company.name, "website" => { "not" => "a string" } })

    get admin_inbox_path
    assert_response :success
  end

  test "a decision clicked on the page removes only its row and shows the message, without rebuilding the inbox" do
    add_companies(1, from: 0)
    create = Candidate.find_by!(proposed_subject: true, payload: { "name" => "Queries Fission 0" })

    post admin_inbox_decide_path(create.id, "no"), params: { ids: [ create.id ] }, as: :turbo_stream

    assert_response :success
    assert_equal "text/vnd.turbo-stream.html", response.media_type
    # The row becomes a receipt where it was, with the focus and the Undo (Design).
    assert_select "turbo-stream[action=replace][target=inbox-item-#{create.id}] template li.nd-inbox__recent#inbox-item-#{create.id}[tabindex='-1'][data-controller=receipt]" do
      assert_select "span.type-body", "Said no to Queries Fission 0"
      assert_select "form[action=?]", admin_inbox_undo_path
    end
    assert_select "turbo-stream[action=update][target=admin-flash] template", /Said no/
    assert_select "turbo-stream[action=update][target=admin-flash] template form[action=?]", admin_inbox_undo_path
    assert create.reload.status_rejected?
  end

  test "without Turbo, a decision still redirects to Today with its message" do
    add_companies(1, from: 0)
    create = Candidate.find_by!(proposed_subject: true, payload: { "name" => "Queries Fission 0" })

    post admin_inbox_decide_path(create.id, "no"), params: { ids: [ create.id ] }

    assert_redirected_to admin_inbox_path
    assert_equal "Said no. It's kept in Leads.", flash[:notice]
  end
end
