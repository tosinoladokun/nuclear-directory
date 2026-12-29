require "test_helper"

# Looking up an item's number after it was decided shows the item and how it
# was decided, with nothing to press (#538).
class Admin::ClosedItemTest < ActionDispatch::IntegrationTest
  QUOTE = "Closed Fission Co holds a license."

  setup do
    sign_in_as users(:admin)
    @page = Source.create!(url: "https://example.com/closed", source_kind: "web_page", crawl_status: "ok", content_sha256: "sha", content_text: QUOTE)
    @company = Organization.create!(name: "Closed Fission Co").tap { |company| company.verify!(by: "human:tosin") }
    Evidence.create!(subject: @company, source: @page, quote: QUOTE, found_by: "human")
    @claim = Candidate.create!(source: @page, kind: "organization", payload: { "name" => @company.name }, quote: QUOTE,
      status: "matched", subject_type: "Organization", subject_id: @company.id, ai_recommendation: "recommend_publish", ai_source_sha256: "sha")
  end

  def look_up(claim)
    get admin_checks_path(go: "##{claim.id}")
    follow_redirect!
    assert_response :success
    assert_select "#proposed .nd-claim-no", "##{claim.id}"
    assert_select "#proposed blockquote", /#{Regexp.escape(claim.quote)}/
    assert_select "button", text: /\A(Approve|Reject|Close)/, count: 0
    assert_select "input[type=submit]", 0
  end

  test "after Close: already on the site, its number shows its quote and that it was closed" do
    post close_admin_candidates_path, params: { candidate_id: @claim.id }
    assert_equal "confirmed", @claim.reload.status

    look_up(@claim)

    assert_select "#proposed", /Closed: already on the site, by tosin · \d+ \w+ \d\d:\d\d/
    assert_select "#proposed", /Note: Confirmed by tosin: identical to Closed Fission Co as decided/
    assert_select ".nd-decide__result", /Closed: already on the site, by tosin/
  end

  test "one closed by the system says so, and why" do
    @claim.update!(status: "confirmed", notes: "Replaced by candidate #12: a newer issue of the source says the same")

    look_up(@claim)

    assert_select "#proposed", /Closed automatically\s+Note: Replaced by #12: a newer issue of the source says the same/
  end

  test "an approved or rejected one shows the item too; an approved one's old note isn't shown" do
    @claim.update!(status: "merged", notes: "unsure", reviewed_by: "human:tosin", reviewed_at: Time.current)
    look_up(@claim)
    assert_select "#proposed", /Approved by tosin/
    assert_select "#proposed", text: /unsure/, count: 0

    @claim.update!(status: "rejected", notes: "Not nuclear")
    look_up(@claim)
    assert_select "#proposed", /Rejected by tosin.*Note: Not nuclear/m
  end

  test "a copy closed with the claim it repeats isn't put down to a person" do
    @claim.update!(status: "confirmed", notes: "Same as candidate #12, approved from another page", reviewed_by: "human:tosin", reviewed_at: Time.current)

    look_up(@claim)

    assert_select "#proposed", /Closed automatically · \d+ \w+ \d\d:\d\d\s+Note: Same as #12, approved from another page/
    assert_select "#proposed", text: /tosin/, count: 0
  end

  test "a decided item shows its own values, not a comparison with what the record says now" do
    @company.update!(hq_city: "Boston")
    @claim.update!(payload: { "name" => "Closed Fission", "hq_city" => "Austin" }, status: "rejected", reviewed_by: "human:tosin", reviewed_at: Time.current)
    look_up(@claim)
    assert_select "#proposed dd", "Austin"
    assert_select "#proposed", text: /Boston|→/, count: 0

    @claim.update!(payload: { "name" => "Closed Fission" })
    look_up(@claim)
    assert_select "#proposed", text: /Approving adds/, count: 0

    @claim.update!(status: "merged")
    look_up(@claim)
    assert_select "#proposed", /Values as approved:/
  end

  test "a rejected claim with no record opens to read, not to edit" do
    claim = Candidate.create!(source: @page, kind: "organization", payload: { "name" => "Turned Down Co" }, quote: "Turned Down Co.",
      status: "needs_review", notes: "new company")
    post reject_admin_candidates_path, params: { candidate_id: claim.id, reasons: { claim.id.to_s => "Not a company" } }
    assert_equal "rejected", claim.reload.status

    look_up(claim)

    assert_select "h1", /Item\s+##{claim.id}/
    assert_select "#proposed", /Rejected by tosin.*Note: Not a company/m
  end

  test "a claim on another record isn't shown on this one's page" do
    other = Organization.create!(name: "Other Co")
    @claim.update!(status: "rejected", reviewed_by: "human:tosin", reviewed_at: Time.current)

    get admin_fact_path(type: "Organization", id: other.id, from: "checks", claim: @claim.id)

    assert_select "#proposed", 0
    assert_select ".nd-decide__result", 0
  end
end
