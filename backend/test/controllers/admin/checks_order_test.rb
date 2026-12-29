require "test_helper"

# Previous, Next and where a decision goes follow Checks as it's shown (#539):
# grouped by what to do, a page at a time, not oldest first overall.
class Admin::ChecksOrderTest < ActionDispatch::IntegrationTest
  setup do
    sign_in_as users(:admin)
    @source = Source.create!(url: "https://www.nrc.gov/order.html", source_kind: "nrc_reactor_list", crawl_status: "ok", content_sha256: "sha")
    older = CrawlRun.create!(stage: "crawl", source_kind: "nrc_reactor_list", status: "succeeded", started_at: 3.days.ago)
    Candidate.create!(source: @source, kind: "organization", payload: { "name" => "Earlier Co" }, quote: "q", crawl_run: older, status: "rejected")
    @run = CrawlRun.create!(stage: "crawl", source_kind: "nrc_reactor_list", status: "succeeded", started_at: 2.days.ago)
    # Oldest first: decide, ready, decide, ready.
    @decide1, @ready1, @decide2, @ready2 = %w[Decide1 Ready1 Decide2 Ready2].map { |name| claim("#{name} Co") }
    DataQuality::Recommendations.record("#{@ready1.id} approve: listed\n#{@ready2.id} approve: listed", by: "human:tosin")
    @back = admin_checks_path(source: "nrc_reactor_list")
  end

  def claim(name, attached: true)
    company = Organization.create!(name:) if attached
    Candidate.create!(source: @source, kind: "organization", payload: { "name" => name, "hq_city" => "Austin" }, quote: "#{name} is in Austin.", crawl_run: @run,
      status: (attached ? "matched" : "needs_review"), subject_type: company && "Organization", subject_id: company&.id, ai_recommendation: "recommend_publish", ai_reason: "Listed.", ai_source_sha256: "sha")
  end

  def shown(path) = get(path).then { css_select("li.nd-wait[id^=claim-]").map { |row| row["id"].delete_prefix("claim-").to_i } }

  def fact_page(claim, back: @back) = admin_fact_path(type: "Organization", id: claim.subject_id, from: "checks", back:, claim: claim.id)

  def claim_in(path) = path[%r{(?:claim=|candidates/)(\d+)}, 1].to_i

  # Every page Next goes through from this one, by claim id, with "2 of 4" checked on the way.
  def walk(path, total:)
    ids = []
    while path
      get path
      ids << claim_in(path)
      assert_select ".nd-itemnav", /#{ids.size} of #{total}/
      path = css_select(".nd-itemnav a[rel=next]").first&.[]("href")
      next unless path

      get path
      assert_equal ids.last, claim_in(css_select(".nd-itemnav a[rel=prev]").first["href"]), "Previous leads back"
    end
    ids
  end

  test "Next on the fact page goes through the rows as Checks shows them, across groups" do
    rows = shown(@back)

    assert_equal [ @ready1, @ready2, @decide1, @decide2 ].map(&:id), rows
    assert_equal rows, walk(fact_page(@ready1), total: 4)
  end

  test "Next on the edit page goes the same way, and approving opens the next row shown" do
    assert_equal shown(@back), walk(edit_admin_candidate_path(@ready1, back: @back), total: 4)

    patch admin_candidate_path(@ready2, back: @back), params: { values: { name: "Ready2 Co" } }
    assert_redirected_to edit_admin_candidate_path(@decide1, back: @back)
  end

  test "approving on the fact page goes on to the next row shown" do
    get fact_page(@ready2)
    following = css_select(".nd-decide input[name=next]").first["value"]

    assert_equal fact_page(@decide1), following
  end

  test "each page of Checks is grouped on its own, from the page the item was opened from" do
    stub_const(Admin::ChecksController, :PAGE, 3) do
      first = shown(@back)
      second = shown(admin_checks_path(source: "nrc_reactor_list", after: @decide2.id))
      assert_equal [ @ready1, @decide1, @decide2 ].map(&:id), first
      assert_equal first + second, walk(fact_page(@ready1), total: 4)

      # Opened from a page that starts after the first claim.
      back = admin_checks_path(source: "nrc_reactor_list", after: @decide1.id)
      assert_equal [ @ready1, @ready2, @decide2 ].map(&:id), shown(back)
      get fact_page(@ready1, back:)
      assert_select ".nd-itemnav", /2 of 4/
      assert_equal [ @decide1.id, @ready2.id ], css_select(".nd-itemnav a").map { |link| claim_in(link["href"]) }
    end
  end

  test "deciding through a page reaches the next page's rows after it, not pulled in behind" do
    stub_const(Admin::ChecksController, :PAGE, 3) do
      rows = shown(@back) + [ @ready2.id ]
      # Opened as Checks links it, then wherever each decision goes.
      seen = []
      path = css_select("#claim-#{rows.first} .type-subject a").first["href"]
      while path != @back
        get path
        seen << claim_in(path)
        post reject_admin_candidates_path, params: { candidate_id: seen.last, back: @back, next: css_select(".nd-decide input[name=next]").first&.[]("value") }
        path = response.location.delete_prefix("http://www.example.com")
      end
      assert_equal rows, seen
    end
  end

  test "approving through a page from Edit goes on the same way" do
    stub_const(Admin::ChecksController, :PAGE, 3) do
      rows = shown(@back) + [ @ready2.id ]
      seen = []
      path = css_select("#claim-#{rows.first} a").find { |link| link.text == "Edit" }["href"]
      until path.start_with?(@back)
        seen << claim_in(path)
        get path
        patch css_select("form[action*='candidates/#{seen.last}']").first["action"], params: { values: { name: Candidate.find(seen.last).payload["name"] } }
        path = response.location.delete_prefix("http://www.example.com")
      end
      assert_equal rows, seen
    end
  end

  test "a page of added facts keeps its place after the fact it started from is decided" do
    facts = [ [ "Organization", 5, nil ], [ "Organization", 9, nil ], [ "Facility", 2, nil ] ].sort_by { |type, id, _| [ DataQuality::Review.fact_kinds.index(type.underscore), id ] }
    rows = [ [ "Organization", 1, 11 ], *facts ]
    order = CheckOrder.new(rows, start: { "after" => "done", "pending_after" => "organization:7" }) { |page| page.reverse }

    # Before the page: the claim and organization 5; organization 9 starts it.
    before = rows.index([ "Organization", 9, nil ])
    assert_equal rows.first(before).first, order.position(rows.drop(before).last)[:previous]
  end

  test "pages with nothing to open aren't grouped" do
    stub_const(Admin::ChecksController, :PAGE, 1) do
      grouped = []
      rows = [ [ "Organization", 1, 11 ], [ "Organization", 5, nil ], [ "Organization", 9, nil ] ]
      order = CheckOrder.new(rows, keep: ->(row) { row[2] }) { |page| grouped.concat(page) }

      assert_nil order.position(rows.first)[:next]
      assert_equal rows.first(1), grouped
    end
  end

  test "a claim with no fact yet keeps its place on Edit and is stepped over on fact pages" do
    unattached = claim("Unattached Co", attached: false)
    rows = shown(@back)

    assert_includes rows, unattached.id
    assert_equal rows, walk(edit_admin_candidate_path(rows.first, back: @back), total: 5)
    assert_equal rows - [ unattached.id ], walk(fact_page(@ready1), total: 4)
  end

  test "facts with no claim come after the claims to decide and before what's not ready, as shown" do
    # A source's first batch waits for Data Quality, so this one is Not yours yet.
    held = claim("Held Co")
    held.update!(source: Source.create!(url: "https://www.example.com/first.html", source_kind: "web_page", crawl_status: "ok", content_sha256: "sha"))
    back = admin_checks_path(category: "facts")
    get back
    rows = css_select("li.nd-wait").map { |row| row["id"] }
    facts = rows.select { |row| row.start_with?("fact-") }
    assert_equal "claim-#{@decide2.id}", rows[rows.index(facts.first) - 1]
    assert_equal "claim-#{held.id}", rows[rows.index(facts.last) + 1]
    fact_path = ->(row) { row.split("-").then { |_, type, id| admin_fact_path(type:, id:, from: "checks", back:) } }

    get fact_page(@decide2, back:)
    assert_select ".nd-itemnav a[rel=next][href=?]", fact_path.(facts.first)
    get fact_path.(facts.last)
    assert_select ".nd-itemnav", /#{rows.index(facts.last) + 1} of #{rows.size}/
    assert_select ".nd-itemnav a[rel=next][href=?]", fact_page(held, back:)
  end
end
