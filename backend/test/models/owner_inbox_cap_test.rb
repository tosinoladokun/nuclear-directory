require "test_helper"

# PM, 10 Nov (20 a day from 24 Dec): at most CREATES_A_DAY new companies to create a day in Tosin's inbox, best-sourced first; the rest wait
# for the next day. Plants and facts aren't counted.
class OwnerInboxCapTest < ActiveSupport::TestCase
  setup do
    @page = Source.create!(url: "https://www.nrc.gov/test/cap.html", source_kind: "dummy", crawl_status: "ok", content_sha256: "sha", content_text: "q")
    # An earlier batch from this source, so these claims aren't its first (which Data Quality reads).
    first = CrawlRun.create!(source_kind: "dummy", stage: "crawl", status: "succeeded", started_at: 2.days.ago)
    Candidate.create!(source: @page, crawl_run: first, kind: "organization", payload: { "name" => "x" }, quote: "q", status: "rejected")
    @run = CrawlRun.create!(source_kind: "dummy", stage: "crawl", status: "succeeded", started_at: 1.day.ago)
  end

  # A pending company with a sourced role and its new-company claim, named on `pages` pages.
  def new_company(name, pages: 1)
    company = give_sourced_role(Organization.create!(name:, verification_status: "pending"))
    pages.times.map do |n|
      source = n.zero? ? @page : Source.create!(url: "https://example.com/#{name.parameterize}/#{n}", source_kind: "dummy", crawl_status: "ok",
        content_sha256: "sha", content_text: "q")
      Candidate.create!(source:, crawl_run: @run, kind: "organization", payload: { "name" => name }, quote: "q", status: "matched",
        subject_type: "Organization", subject_id: company.id, proposed_subject: true, ai_recommendation: "recommend_publish", ai_source_sha256: "sha")
    end
    company
  end

  def shown_names(inbox = OwnerInbox.new)
    inbox.sections["new_record"].map { |entry| Candidate.find(entry.item.candidate_id).payload["name"] }
  end

  test "twenty a day, best-sourced first; the rest wait and are counted; decided today counts against the ten" do
    best = new_company("Best Sourced Co", pages: 3)
    (OwnerInbox::CREATES_A_DAY + 1).times { |n| new_company("Plain Co #{n}") }
    inbox = OwnerInbox.new
    names = shown_names(inbox)
    assert_equal 20, names.size
    assert_equal "Best Sourced Co", names.first, "most pages first"
    assert_equal 2, inbox.companies_waiting
    assert_equal 20 + inbox.records.size, inbox.size

    3.times { |n| Organization.find_by!(name: "Plain Co #{n}").verify!(by: "human:tosin") }
    VerificationEvent.correct_history { VerificationEvent.where(subject_type: "Organization", to_status: "verified").update_all(created_at: Time.current) }
    assert_equal 17, shown_names.size, "three decided today"
    assert_includes shown_names, best.name

    travel 1.day do
      assert_equal 20, shown_names.size, "a new day, twenty again"
    end
  end

  test "the day is Pacific: an evening's decisions don't use up the next day's twenty" do
    pacific = Time.find_zone(Today::ZONE)
    3.times { |n| new_company("Evening Co #{n}").verify!(by: "human:tosin") }
    decided_at = ->(time) { VerificationEvent.correct_history { VerificationEvent.where(subject_type: "Organization", to_status: "verified").update_all(created_at: time) } }

    decided_at.call(pacific.local(2026, 12, 27, 20, 30)) # 04:30 UTC on the 28th
    assert_equal 17, OwnerInbox.new.creates_left(now: pacific.local(2026, 12, 27, 23, 59)), "still that evening"
    assert_equal 20, OwnerInbox.new.creates_left(now: pacific.local(2026, 12, 28, 0, 1)), "past midnight Pacific"

    decided_at.call(pacific.local(2026, 12, 28, 9, 0))
    assert_equal 17, OwnerInbox.new.creates_left(now: pacific.local(2026, 12, 28, 16, 30)), "4 pm, midnight UTC, is the same day"
  end

  test "a company is one slot however many fields its pages give, ranked by distinct pages" do
    spread = give_sourced_role(Organization.create!(name: "Spread Co", verification_status: "pending"))
    4.times do |n|
      source = Source.create!(url: "https://spread.example/#{n}", source_kind: "dummy", crawl_status: "ok", content_sha256: "sha", content_text: "q")
      Candidate.create!(source:, crawl_run: @run, kind: "organization", payload: { "name" => "Spread Co", "hq_city" => "City #{n}" }, quote: "q",
        status: "matched", subject_type: "Organization", subject_id: spread.id, proposed_subject: true, ai_recommendation: "recommend_publish", ai_source_sha256: "sha")
    end
    new_company("Twice Co", pages: 2)
    20.times { |n| new_company("Plain Co #{n}") }
    inbox = OwnerInbox.new
    assert_equal spread.id, inbox.ranked_companies.first, "four distinct pages"
    assert_equal 20, inbox.shown_companies.size
    assert_equal 2, inbox.companies_waiting
  end

  test "findings of the owner's own Enrich click stay off Today; the nightly's and Data Quality's stay (24 Dec)" do
    mine = give_sourced_role(Organization.create!(name: "Clicked Co", verification_status: "verified", verified_by: "human:tosin",
      enrich_requested_at: 1.hour.ago, enrich_requested_by: "owner"))
    batch = give_sourced_role(Organization.create!(name: "Batch Co", verification_status: "verified", verified_by: "human:tosin",
      enrich_requested_at: 1.hour.ago, enrich_requested_by: "dq"))
    night = give_sourced_role(Organization.create!(name: "Night Co", verification_status: "verified", verified_by: "human:tosin", enrich_requested_at: 1.hour.ago))
    claims = [ mine, batch, night ].to_h do |company|
      page = Source.create!(url: "https://#{company.name.parameterize}.example/about", source_kind: "company_pages", crawl_status: "ok", content_sha256: "sha",
        content_text: "q", enrich_organization_id: company.id)
      # An earlier batch from this page, so these claims aren't its first (which Data Quality reads).
      Candidate.create!(source: page, crawl_run: CrawlRun.create!(source_kind: "company_pages", stage: "crawl", status: "succeeded", started_at: 3.days.ago),
        kind: "organization", payload: { "name" => "x" }, quote: "q", status: "rejected", created_at: 3.days.ago)
      claim = Candidate.create!(source: page, crawl_run: @run, kind: "organization", payload: { "name" => company.name, "hq_city" => "Austin" }, quote: "q",
        status: "matched", subject_type: "Organization", subject_id: company.id, ai_recommendation: "recommend_publish", ai_source_sha256: "sha", dq_recommendation: "approve")
      claim.update_columns(dq_payload_sha256: DataQuality::Recommendations.digest(claim))
      [ company, claim ]
    end
    inbox = OwnerInbox.new
    shown = inbox.groups.values.flatten.map(&:id)
    assert_not_includes shown, claims[mine].id, "his own click's finding is on its Enrich page"
    assert_includes shown, claims[batch].id
    assert_includes shown, claims[night].id
    assert_includes Admin::RecordEnrichController.finding_ids(mine), claims[mine].id, "and there"

    # A finding made before his click, or about another company on the page, stays in Today.
    claims[mine].update_columns(created_at: 2.hours.ago)
    assert_includes OwnerInbox.new.groups.values.flatten.map(&:id), claims[mine].id
  end

  test "his own click's SEC record findings stay off Today too; other sources naming the company stay in it (Copilot)" do
    company = give_sourced_role(Organization.create!(name: "Filer Co", verification_status: "verified", verified_by: "human:tosin", sec_cik: "0001234567",
      enrich_requested_at: 1.hour.ago, enrich_requested_by: "owner"))
    make = lambda do |url, kind, organization_id|
      page = Source.create!(url:, source_kind: kind, crawl_status: "ok", content_sha256: "sha", content_text: "q", enrich_organization_id: organization_id)
      Candidate.create!(source: page, crawl_run: CrawlRun.create!(source_kind: kind, stage: "crawl", status: "succeeded", started_at: 2.days.ago),
        kind: "organization", payload: { "name" => "x" }, quote: "q", status: "rejected", created_at: 3.days.ago)
      Candidate.create!(source: page, crawl_run: @run, kind: "organization", payload: { "name" => "Filer Co", "hq_city" => "Austin" }, quote: "q", status: "matched",
        subject_type: "Organization", subject_id: company.id, ai_recommendation: "recommend_publish", ai_source_sha256: "sha", dq_recommendation: "approve").tap do |claim|
        claim.update_columns(dq_payload_sha256: DataQuality::Recommendations.digest(claim))
      end
    end
    edgar = make.call(format(DataQuality::Plugins::CompanyPages::EDGAR, 1234567), "company_pages", nil)
    ticker = make.call("https://www.sec.gov/files/company_tickers.json#0001234567", "sec_ticker_ciks", company.id)
    shown = OwnerInbox.new.groups.values.flatten.map(&:id)
    assert_not_includes shown, edgar.id, "its SEC record is read for his click"
    assert_includes shown, ticker.id, "the nightly CIK claims stay in Today"
  end

  test "the waiting count covers every pending company, beyond the rows fetched" do
    3.times { |n| give_sourced_role(Organization.create!(name: "Bare Co #{n}", verification_status: "pending")) }
    inbox = OwnerInbox.new
    silence_warnings { OwnerInbox.const_set(:CREATES_A_DAY, 1) }
    total = inbox.pending_company_count
    assert_operator total, :>=, 3
    assert_equal total - 1, OwnerInbox.new.companies_waiting
  ensure
    silence_warnings { OwnerInbox.const_set(:CREATES_A_DAY, 20) }
  end

  test "the most complete come first (website, description, HQ), then the best-sourced" do
    well_sourced = new_company("Many Pages Co", pages: 3)
    complete = new_company("Complete Co")
    complete.update_columns(website: "https://complete.example", description: "Builds reactors.", hq_city: "Austin")
    assert_equal [ complete.id, well_sourced.id ], OwnerInbox.new.ranked_companies.first(2)
  end

  test "a role riding with its Create is ranked under its company, never as a company of its own; a proposed role never takes the Create (Copilot)" do
    company = new_company("Role Rider Co")
    # A company without a proposing claim of its own (pending already), so a proposed role could have taken the Create.
    Candidate.where(subject_type: "Organization", subject_id: company.id).update_all(proposed_subject: false)
    role = OrganizationRole.create!(organization: company, role: Role.find_or_create_by!(key: "fuel") { |r| r.name = "Fuel" }, verification_status: "pending")
    claim = Candidate.create!(source: @page, crawl_run: @run, kind: "organization_role", payload: { "organization" => { "name" => company.name }, "role" => "fuel" },
      quote: "q", status: "matched", subject_type: "OrganizationRole", subject_id: role.id, proposed_subject: true,
      ai_recommendation: "recommend_publish", ai_source_sha256: "sha")
    DataQuality::Recommendations.record("#{claim.id} approve: its own page", by: "human:dq")

    inbox = OwnerInbox.new
    assert_equal [ company.id ], inbox.ranked_companies & [ company.id, role.id ], "ranked by its company only"
    assert_not_includes inbox.ranked_companies, role.id
    create = inbox.sections["new_record"].find { |entry| Candidate.find(entry.item.candidate_id).payload["name"] == company.name }
    assert_equal "organization", Candidate.find(create.item.candidate_id).kind, "the Create stays the company's"
    assert_includes create.copy_ids, claim.id, "the role rides with it"
  end
end
