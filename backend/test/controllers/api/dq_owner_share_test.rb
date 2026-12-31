require "test_helper"
require_relative "../../data_quality/support/dummy_plugin"

# Data Quality proposes a new share for a company that already owns part of a plant: one change, old → new, for Tosin.
class Api::DqOwnerShareTest < ActionDispatch::IntegrationTest
  TOKEN = "dq-test-token".freeze
  QUOTE = "Subsequently, PNM's interest in PVNGS represents 7.3% and 288 MW.".freeze

  setup do
    ENV["DQ_AGENT_TOKEN_DIGEST"] = Digest::SHA256.hexdigest(TOKEN)
    human = { verification_status: "verified", verified_by: "human:tosin" }
    @plant = Facility.create!(name: "Palo Verde", facility_type: "power_reactor", state: "AZ", **human)
    @pnm = Organization.create!(name: "PNM", **human)
    @pnm.aliases.create!(alias: "PNM")
    @eia = Source.create!(url: "https://example.com/eia-owners", source_kind: "dummy", crawl_status: "ok", content_sha256: "eia", content_text: "PNM 0.102")
    @page = Source.create!(url: "https://example.com/pnm-2023", source_kind: "dummy", crawl_status: "ok", content_sha256: "pnm", content_text: QUOTE)
    @link = FacilityRelationship.create!(organization: @pnm, facility: @plant, relationship_type: "owns", ownership_pct: 10.2, **human)
    Evidence.create!(subject: @link, source: @eia, quote: "PNM 0.102", found_by: "crawler")
  end

  teardown do
    ENV.delete("DQ_AGENT_TOKEN_DIGEST")
    Api::Dq::MatchingController::RATE_LIMIT_STORE.clear
  end

  def act(*rows) = post(api_dq_matching_path, params: { actions: rows }, as: :json, headers: { "Authorization" => "Bearer #{TOKEN}" })
  def results = response.parsed_body["results"]
  def share(target: @plant.id, owner: @pnm.id, share: "7.3", quote: QUOTE, **rest) =
    { action: "propose_owner_share", target:, owner:, share:, quote:, source_url: @page.url, reason: "PNM's 2023 annual report", **rest }
  def match! = DataQuality::Stages::Match.call(plugin: DummyPlugin.new)

  test "a change for Tosin, old → new; approving it saves the share with its quote, and EIA's next read doesn't put the old one back" do
    act(share)
    assert results.sole["ok"], results.inspect
    claim = Candidate.find(results.sole["id"])
    match!
    assert_equal [ "FacilityRelationship", @link.id ], claim.reload.values_at(:subject_type, :subject_id), claim.notes
    assert_equal "change", DataQuality::Review.inbox_kind(claim)
    changes = DataQuality::Differences.changes(claim, DataQuality::DirectoryClient.new.attached_record(claim), directory: DataQuality::DirectoryClient.new)
    assert_equal({ "ownership_pct" => [ 10.2, 7.3 ] }, changes.to_h.transform_values { |pair| pair.map(&:to_f) })
    act({ id: claim.id, action: "recommend", verdict: "approve", reason: "Its annual report" })
    assert_empty OwnerInbox.new.checked.map { |entry| entry.item.candidate_id }, "a change is decided on its own, never in Yes to all"
    assert_equal 10.2, @link.reload.ownership_pct.to_f, "nothing changes before Tosin decides"

    assert DataQuality::Review.approve([ claim.id ], by: "human:tosin").sole.ok?, claim.reload.notes
    assert_equal 7.3, @link.reload.ownership_pct.to_f
    assert_includes @link.evidence.pluck(:source_id, :quote), [ @page.id, QUOTE ]

    again = Candidate.create!(source: @eia, kind: "facility_relationship", status: "new", quote: "PNM 0.102", payload: claim.payload.merge("ownership_pct" => "10.2"))
    match!
    assert_equal 7.3, @link.reload.ownership_pct.to_f
    assert_not again.reload.status_merged?, again.notes
    result = DataQuality::DirectoryClient.new.write_fact(again.tap { |c| c.subject_type, c.subject_id = "FacilityRelationship", @link.id }, confidence: 0.99, crawl_run: nil)
    assert_not result.success?, "the pipeline can't write over it either"
    assert_equal 7.3, @link.reload.ownership_pct.to_f
  end

  test "a share where none was stated is Tosin's to decide on its own too, never in a bulk Yes" do
    @link.update_columns(ownership_pct: nil)
    act(share)
    claim = Candidate.find(results.sole["id"])
    match!
    act({ id: claim.id, action: "recommend", verdict: "approve", reason: "Its annual report" })
    claim.reload
    assert DataQuality::Review.only_fills?(claim, directory: DataQuality::DirectoryClient.new)
    assert_equal DataQuality::Review::SHARE_CHANGE, DataQuality::Review.held_reason(claim)
    assert_not OwnerInbox.judged?(claim)
    assert_empty OwnerInbox.new.checked.map { |entry| entry.item.candidate_id }
    item = DataQuality::Recommendations::Item.new(candidate_id: claim.id, call: claim.dq_recommendation, reason: claim.dq_reason, snapshot: claim.dq_payload_sha256,
      claim: nil, subject_type: claim.subject_type, subject_id: claim.subject_id, why: nil, waiting: true)
    assert DataQuality::Recommendations.accept([ item ], by: "human:tosin", first_hand: true).none?(&:ok?), "a bulk accept refuses it under the lock too"
    assert_nil @link.reload.ownership_pct
    assert DataQuality::Review.approve([ claim.id ], by: "human:tosin").sole.ok?
    assert_equal 7.3, @link.reload.ownership_pct.to_f
  end

  test "the quote must state that share as a percentage" do
    act(share(quote: "PNM's interest is 17.3%."), share(quote: "PNM's interest is 7.35%."), share(quote: "PNM has 7.3 MW."),
      share(share: "7.333"), share(share: "0"), share(share: "101", quote: "101%"), share(owner: ""))
    3.times { |index| assert_match "the quote must state the share, like 7.3% or 7.3 percent", results[index]["error"] }
    3.upto(5) { |index| assert_match "at most two decimal places", results[index]["error"] }
    assert_match "give the owner", results[6]["error"]
    [ [ "about 20 percent of the total", "20" ], [ "20.0%", "20" ], [ "7.30 per cent", "7.3" ], [ "(17.49%)", "17.49" ] ].each do |quote, number|
      assert DataQuality::Matching.share_stated?(quote, number), quote
    end
    assert_not DataQuality::Matching.share_stated?("120 percent", "20")
  end

  test "only for an owner the plant has now, with a share that differs, and one proposal at a time" do
    other = Organization.create!(name: "SRP", verification_status: "verified", verified_by: "human:tosin")
    act(share(owner: other.id), share(share: "10.20%", quote: "PNM owns 10.2%."))
    assert_match "SRP has no current, published owns link to Palo Verde", results[0]["error"]
    assert_match "is already 10.2%", results[1]["error"]

    act(share(request_key: "pnm"), share(request_key: "pnm"), share(share: "8", quote: "PNM owns 8%."))
    first = results[0]["id"]
    assert_equal first, results[1]["id"], "a retry returns the same claim"
    assert_match "the share proposal ##{first} (7.3%) for PNM is still open", results[2]["error"]
    assert_nil DataQuality::Matching.undo(DqAction.find_by!(request_key: "pnm").id)
    assert_equal "rejected", Candidate.find(first).status

    { ended_on: Date.yesterday, started_on: Date.tomorrow }.each do |field, date|
      @link.update_columns(field => date)
      act(share)
      assert_match "no current, published owns link", results.sole["error"], field
      @link.update_columns(field => nil)
    end
    @pnm.update_columns(verification_status: "pending")
    act(share)
    assert_match "no current, published owns link", results.sole["error"], "its company isn't public"
  end

  test "names that match another link by the time it's matched go to review" do
    act(share)
    claim = Candidate.find(results.sole["id"])
    @plant.update!(name: "Palo Verde Station")
    human = { verification_status: "verified", verified_by: "human:tosin" }
    twin = FacilityRelationship.create!(organization: @pnm, facility: Facility.create!(name: "Palo Verde", facility_type: "power_reactor", **human),
      relationship_type: "owns", ownership_pct: 50, **human)
    match!
    assert_nil claim.reload.subject_id
    assert_match "proposed for the ownership link ##{@link.id}", claim.notes
    assert_equal 50, twin.reload.ownership_pct
  end
end
