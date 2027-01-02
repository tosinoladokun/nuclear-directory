require "test_helper"
require_relative "../../data_quality/support/dummy_plugin"

# #548 option a: Data Quality's agent settles company claims through a
# token-only API; nothing it does publishes, and each action can be undone.
class Api::DqMatchingTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  TOKEN = "dq-test-token".freeze

  setup do
    ENV["DQ_AGENT_TOKEN_DIGEST"] = Digest::SHA256.hexdigest(TOKEN)
    @holtec = Organization.create!(name: "Holtec International", verification_status: "verified", verified_by: "human:tosin")
    @holtec.aliases.create!(alias: "Holtec International")
    @page = Source.create!(url: "https://www.nrc.gov/test/dq.html", source_kind: "dummy", crawl_status: "ok", content_sha256: "sha",
      content_text: "Licensee: Holtec. Licensee: Fresh Fission LLC. Licensee: Child Fission.")
  end

  teardown do
    ENV.delete("DQ_AGENT_TOKEN_DIGEST")
    Api::Dq::MatchingController::RATE_LIMIT_STORE.clear
  end

  def claim(name, quote: "Licensee: #{name}.", **payload) = Candidate.create!(source: @page, kind: "organization", status: "needs_review",
    payload: { "name" => name, **payload }, quote:, notes: %(no exact match for "#{name}"))
  def act(*rows, token: TOKEN) = post(api_dq_matching_path, params: { actions: rows }, as: :json, headers: { "Authorization" => "Bearer #{token}" })
  def results = response.parsed_body["results"]

  test "no token configured, or a malformed digest: the endpoint doesn't exist" do
    ENV.delete("DQ_AGENT_TOKEN_DIGEST")
    act({ id: 1, action: "close", reason: "x" })
    assert_response :not_found
    ENV["DQ_AGENT_TOKEN_DIGEST"] = "not-a-digest"
    act({ id: 1, action: "close", reason: "x" })
    assert_response :not_found
  end

  test "a wrong, missing or cookie-only request is refused, without echoing anything" do
    act({ id: 1, action: "close", reason: "x" }, token: "wrong")
    assert_response :unauthorized
    assert_equal({ "error" => "unauthorized" }, response.parsed_body)
    assert_not_includes response.body, ENV["DQ_AGENT_TOKEN_DIGEST"]
    post api_dq_matching_path, params: { actions: [] }, as: :json
    assert_response :unauthorized
    sign_in_as users(:admin)
    post api_dq_matching_path, params: { actions: [] }, as: :json
    assert_response :unauthorized, "an admin's session cookie is never enough"
  end

  test "the rate limit trips before auth, so guessing isn't free" do
    61.times { act({ id: 1, action: "close", reason: "x" }, token: "wrong") }
    assert_response :too_many_requests
  ensure
    Api::Dq::MatchingController::RATE_LIMIT_STORE.clear
  end

  test "the token never appears in the log" do
    log = StringIO.new
    old = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(log)
    act({ id: claim("Holtec").id, action: "close", reason: "r" })
    assert_not_includes log.string, TOKEN
  ensure
    Rails.logger = old
  end

  test "a daily cap on new companies, and batches of at most 50" do
    DataQuality::Matching::DAILY_CREATES.times { |i| DqAction.create!(candidate: claim("Cap #{i}"), action: "new", reason: "r", before: {}, by: DataQuality::Matching::BY) }
    act({ id: claim("Fresh Fission LLC").id, action: "new", reason: "r" })
    assert_match "today's limit", results.sole["error"]
    act(*51.times.map { { id: 1, action: "close", reason: "r" } })
    assert_response :unprocessable_content
  end

  test "same_as: a name variant confirms with its source, publishing nothing new; sent again it's a no-op" do
    variant = claim("Holtec")
    act({ id: variant.id, action: "same_as", target: @holtec.slug, reason: "Same company, short name" })
    assert_equal [ true ], results.map { |r| r["ok"] }, results.inspect
    assert_equal [ "confirmed", @holtec.id ], variant.reload.values_at(:status, :subject_id)
    assert Evidence.exists?(subject: @holtec, quote: "Licensee: Holtec.")
    assert_equal [ "Holtec International" ], @holtec.aliases.pluck(:alias), "no alias without add_alias"
    assert_equal DataQuality::Matching::BY, DqAction.sole.by

    act({ id: variant.id, action: "same_as", target: @holtec.id, reason: "again" })
    assert results.sole["ok"]
    assert_equal 1, DqAction.count
  end

  test "same_as with add_alias stays matched, so the new name is a Change for Tosin" do
    variant = claim("Holtec")
    act({ id: variant.id, action: "same_as", target: @holtec.id, reason: "Keep the short name", add_alias: true })
    assert_equal "needs_review", variant.reload.status
    assert_equal "change", DataQuality::Review.inbox_kind(variant)
  end

  test "a target is an id or slug, never a name; unknown or missing is an error, and the claim is left as it was" do
    c = claim("Holtec")
    act({ id: c.id, action: "same_as", target: "Holtec International", reason: "r" }, { id: c.id, action: "same_as", reason: "r" })
    assert_match "no open company", results.first["error"]
    assert_match "give the company", results.second["error"]
    assert_equal "needs_review", c.reload.status
  end

  test "new: a pending company for Tosin's Create; Undo takes it back" do
    c = claim("Fresh Fission LLC")
    act({ id: c.id, action: "new", reason: "A new licensee" })
    company = Organization.find(results.sole["created_ids"].sole)
    assert company.verification_status == "pending"
    assert_equal "dq", DataQuality::Review.inbox_kind(c.reload), "no category yet: Data Quality's"
    give_sourced_role(company)
    assert_equal "new_record", DataQuality::Review.inbox_kind(c.reload)
    assert_includes OwnerInbox.new.sections["new_record"].map { |entry| entry.item.candidate_id }, c.id, "it's in Tosin's inbox"

    post api_dq_matching_undo_path, params: { action_id: DqAction.sole.id }, as: :json, headers: { "Authorization" => "Bearer #{TOKEN}" }
    assert response.parsed_body["ok"], response.parsed_body.inspect
    assert_equal [ "needs_review", nil ], c.reload.values_at(:status, :subject_id)
    assert_equal "rejected", company.reload.verification_status
  end

  test "new: the claim's website, description, short description and HQ are on the pending company, with its quote as evidence" do
    quote = "Fresh Fission LLC, of Austin, Texas, designs microreactors."
    c = claim("Fresh Fission LLC", quote:, "website" => "https://freshfission.example", "description" => "Designs microreactors.",
      "short_description" => "Microreactor designer", "hq_city" => "Austin", "hq_state" => "TX")
    act({ id: c.id, action: "new", reason: "A new licensee" })
    company = Organization.find(results.sole["created_ids"].sole)
    assert_equal [ "pending", "https://freshfission.example", "Designs microreactors.", "Microreactor designer", "Austin", "TX" ],
      company.values_at(:verification_status, :website, :description, :short_description, :hq_city, :hq_state)
    assert_includes company.evidence.pluck(:quote), quote
  end

  test "subsidiary_of: a pending company and a pending link naming the parent" do
    c = claim("Child Fission")
    act({ id: c.id, action: "subsidiary_of", target: @holtec.id, reason: "Holtec's unit" })
    assert results.sole["ok"], results.inspect
    link = Relationship.find_by!(relationship_type: "subsidiary_of", to_organization: @holtec)
    assert_equal "pending", link.verification_status
    link_claim = Candidate.find_by!(subject_type: "Relationship", subject_id: link.id)
    assert_equal "Holtec International", link_claim.payload.dig("to_organization", "name")
    assert_equal "new_fact", DataQuality::Review.inbox_kind(link_claim)
  end

  test "close: rejected with the reason; a lead's name stays in Leads" do
    lead = claim("Maybe Fission", lead: true)
    act({ id: lead.id, action: "close", reason: "Trade press only" })
    assert_equal "rejected", lead.reload.status
    assert_match "Trade press only", lead.notes
    assert Lead.exists?(normalized_name: "maybe fission")
  end

  test "a claim already attached or decided is refused" do
    c = claim("Holtec")
    c.update!(status: "matched", subject_type: "Organization", subject_id: @holtec.id)
    act({ id: c.id, action: "close", reason: "r" })
    assert results.sole["ok"], "skipped, not an error"
    assert_match "skipped: it's already attached or decided", results.sole["error"]
    assert_equal 0, DqAction.count
  end

  test "a retried request with the same key applies once; the new company's history says Data Quality proposed it" do
    c = claim("Fresh Fission LLC")
    2.times { act({ id: c.id, action: "new", reason: "A new licensee", request_key: "batch-1-row-1" }) }
    assert_equal 1, DqAction.count
    company = Organization.find(results.sole["created_ids"].sole)
    event = DataQuality::DirectoryClient.new.verification_history(type: "Organization", id: company.id).last
    assert_equal DataQuality::Matching::BY, event.by
  end

  test "Undo refuses once another claim is attached to what it created" do
    c = claim("Fresh Fission LLC")
    act({ id: c.id, action: "new", reason: "A new licensee" })
    company_id = results.sole["created_ids"].sole
    claim("Fresh Fission LLC").update!(status: "matched", subject_type: "Organization", subject_id: company_id)
    assert_match "claimed since", DataQuality::Matching.undo(DqAction.sole.id)
    assert_nil DqAction.sole.undone_at
  end

  test "Undo of a confirmed same_as takes back the quote it added, and the claim waits again" do
    page = Source.create!(url: "https://example.com/holtec", source_kind: "web_page", crawl_status: "ok", content_sha256: "h")
    Evidence.create!(subject: @holtec, source: page, quote: "Holtec International, of Camden.", found_by: "human")
    variant = claim("Holtec")
    act({ id: variant.id, action: "same_as", target: @holtec.id, reason: "Short name" })
    assert_equal "confirmed", variant.reload.status
    assert Evidence.exists?(subject: @holtec, quote: "Licensee: Holtec.")

    assert_nil DataQuality::Matching.undo(DqAction.sole.id)
    assert_not Evidence.exists?(subject: @holtec, quote: "Licensee: Holtec."), "its quote is taken back"
    assert Evidence.exists?(subject: @holtec, quote: "Holtec International, of Camden."), "the record's own stays"
    assert_equal [ "needs_review", nil ], variant.reload.values_at(:status, :subject_id)
  end

  test "Undo never rejects a created company another claim now points at" do
    c = claim("Fresh Fission LLC")
    act({ id: c.id, action: "new", reason: "A new licensee" })
    company = Organization.find(results.sole["created_ids"].sole)
    Candidate.create!(source: @page, kind: "organization", status: "matched", payload: { "name" => "Fresh Fission LLC" }, quote: "q",
      subject_type: "Organization", subject_id: company.id)
    assert_match "claimed since", DataQuality::Matching.undo(DqAction.sole.id)
    assert_equal "pending", company.reload.verification_status
    assert_equal "needs_review", c.reload.status
  end

  test "a digest with spaces or capitals still works; actions that aren't a list of objects get a 422" do
    ENV["DQ_AGENT_TOKEN_DIGEST"] = "  #{Digest::SHA256.hexdigest(TOKEN).upcase}\n"
    post api_dq_matching_path, params: { actions: "close everything" }, as: :json, headers: { "Authorization" => "Bearer #{TOKEN}" }
    assert_response :unprocessable_content
    post api_dq_matching_path, params: { actions: [ "x" ] }, as: :json, headers: { "Authorization" => "Bearer #{TOKEN}" }
    assert_response :unprocessable_content
  end

  test "a claim reopened after a close is closed again, not taken for a retry" do
    c = claim("Maybe Fission")
    act({ id: c.id, action: "close", reason: "Not a company" })
    c.update!(status: "new", reviewed_by: nil, reviewed_at: nil)
    act({ id: c.id, action: "close", reason: "Still not a company" })
    assert_equal "rejected", c.reload.status
    assert_equal 2, DqAction.count
  end

  test "Undo refuses once the claim was moved, e.g. by a merge repointing it" do
    other = Organization.create!(name: "Holtec Survivor", verification_status: "verified", verified_by: "human:tosin")
    variant = claim("Holtec", quote: "Licensee: Holtec.")
    act({ id: variant.id, action: "same_as", target: @holtec.id, reason: "r", add_alias: true })
    variant.update_columns(subject_id: other.id)
    assert_match "changed since", DataQuality::Matching.undo(DqAction.sole.id)
    assert_equal other.id, variant.reload.subject_id
  end

  test "a claim Data Quality acted on isn't deleted as stale when its source is read again" do
    c = claim("Fresh Fission LLC")
    act({ id: c.id, action: "close", reason: "r" })
    assert_nil DataQuality::Matching.undo(DqAction.sole.id)
    assert_equal "needs_review", c.reload.status
    stale = DataQuality::Stages::Extract.allocate.send(:stale, @page)
    assert_not_includes stale.pluck(:id), c.id
  end

  test "the agent can never remove a person's citation" do
    page = Source.create!(url: "https://example.com/cited", source_kind: "web_page", crawl_status: "ok", content_sha256: "c")
    row = Evidence.create!(subject: @holtec, source: page, quote: "Cited by hand.", found_by: "human")
    Evidence.create!(subject: @holtec, source: @page, quote: "Licensee: Holtec.", found_by: "crawler")
    result = Directory::FactWriter.remove_evidence(type: "Organization", id: @holtec.id, evidence_id: row.id, source_id: page.id,
      quote: "Cited by hand.", by: DataQuality::Matching::BY, reason: "test")
    assert_match "can't remove a quote a person added", result.errors.join
    assert Evidence.exists?(row.id)
  end

  test "close applies to an unattached link claim too, with Undo; the other actions don't" do
    link = Candidate.create!(source: @page, kind: "relationship", status: "needs_review", quote: "q",
      payload: { "from_organization" => { "name" => "DOE" }, "to_organization" => { "name" => "Urenco" }, "relationship_type" => "funds" })
    act({ id: link.id, action: "same_as", target: @holtec.id, reason: "r" }, { id: link.id, action: "close", reason: "Tosin rejected this link on 24 Oct" })
    assert_match "only close applies", results.first["error"]
    assert results.second["ok"], results.inspect
    assert_equal "rejected", link.reload.status
    assert_nil DataQuality::Matching.undo(DqAction.sole.id)
    assert_equal "needs_review", link.reload.status
  end

  test "same_as on a link's end names it as that record and sends the claim back to match; Undo restores it" do
    ge = Organization.create!(name: "GE Vernova", verification_status: "verified", verified_by: "human:tosin")
    cooper = Facility.create!(name: "Cooper Nuclear Station", nrc_docket: "05000298", verification_status: "verified", verified_by: "human:tosin")
    link = Candidate.create!(source: @page, kind: "facility_relationship", status: "needs_review", quote: "q",
      payload: { "organization" => { "name" => "GE" }, "facility" => { "name" => "Cooper", "nrc_docket" => "05000999" }, "relationship_type" => "vendor_for" })
    act({ id: link.id, action: "same_as", end: "nowhere", target: cooper.id, reason: "r" },
      { id: link.id, action: "same_as", end: "facility", target: cooper.id, reason: "Cooper is docket 05000298" })
    assert_match "isn't an end", results.first["error"]
    assert results.second["ok"], results.inspect
    link.reload
    assert_equal "new", link.status
    assert_equal({ "name" => "Cooper Nuclear Station", "nrc_docket" => "05000298", "aliases" => [ "Cooper" ] }, link.payload["facility"])
    assert_equal [ "Facility", cooper.id ], DqAction.sole.values_at(:target_type, :target_id)

    assert_nil DataQuality::Matching.undo(DqAction.sole.id)
    assert_equal [ "needs_review", "Cooper" ], [ link.reload.status, link.payload.dig("facility", "name") ]

    act({ id: link.id, action: "same_as", end: "organization", target: ge.slug, reason: "GE is GE Vernova" })
    assert results.sole["ok"], results.inspect
    assert_equal "GE Vernova", link.reload.payload.dig("organization", "name")
  end

  test "a daily cap on closes, undone ones included" do
    DataQuality::Matching::DAILY_CLOSES.times { |i| DqAction.create!(candidate: claim("Closed #{i}"), action: "close", reason: "r", before: {}, by: DataQuality::Matching::BY, undone_at: (Time.current if i.zero?)) }
    act({ id: claim("One More").id, action: "close", reason: "r" })
    assert_match "today's limit of 300 closes", results.sole["error"]
  end

  test "settling many ends of one source queues its match once" do
    cooper = Facility.create!(name: "Cooper Nuclear Station", nrc_docket: "05000298", verification_status: "verified", verified_by: "human:tosin")
    links = 3.times.map do |i|
      Candidate.create!(source: @page, kind: "facility_relationship", status: "needs_review", quote: "q#{i}",
        payload: { "organization" => { "name" => "Vendor #{i}" }, "facility" => { "name" => "Cooper" }, "relationship_type" => "vendor_for" })
    end
    assert_enqueued_jobs 1, only: DataQuality::RunJob do
      act(*links.map { |link| { id: link.id, action: "same_as", end: "facility", target: cooper.id, reason: "r" } })
    end
  end

  test "both ends of one claim can be settled in one batch; a site keeps its EIA plant ID" do
    ge = Organization.create!(name: "GE Both Ends", verification_status: "verified", verified_by: "human:tosin")
    site = Facility.create!(name: "Both Ends Site", eia_plant_id: "99123", verification_status: "verified", verified_by: "human:tosin")
    link = Candidate.create!(source: @page, kind: "facility_relationship", status: "needs_review", quote: "q",
      payload: { "organization" => { "name" => "GE" }, "facility" => { "name" => "Both Ends" }, "relationship_type" => "vendor_for" })
    act({ id: link.id, action: "same_as", end: "facility", target: site.id, reason: "r" }, { id: link.id, action: "same_as", end: "organization", target: ge.id, reason: "r" })
    assert results.all? { |r| r["ok"] }, results.inspect
    link.reload
    assert_equal "99123", link.payload.dig("facility", "eia_plant_id")
    assert_equal "GE Both Ends", link.payload.dig("organization", "name"), "the second end was settled, not taken for a retry"
    assert_equal 2, DqAction.count
  end

  test "recommend records Data Quality's verdict on a waiting claim, feeds Yes to all, publishes nothing, and can be undone" do
    pending = Organization.create!(name: "Fresh Fission LLC", verification_status: "pending")
    c = Candidate.create!(source: @page, kind: "organization", status: "matched", payload: { "name" => "Fresh Fission LLC" }, quote: "Licensee: Fresh Fission LLC.",
      subject_type: "Organization", subject_id: pending.id, proposed_subject: true)
    act({ id: c.id, action: "recommend", verdict: "approve", reason: "Named on the NRC list" }, { id: c.id, action: "recommend", verdict: "maybe", reason: "r" })
    assert results.first["ok"], results.inspect
    assert_match "verdict must be", results.second["error"]
    c.reload
    assert_equal [ "approve", "Named on the NRC list", DataQuality::Matching::BY ], c.values_at(:dq_recommendation, :dq_reason, :dq_by)
    assert DataQuality::Recommendations.current?(c)
    assert_equal "pending", pending.reload.verification_status, "nothing publishes"

    assert_nil DataQuality::Matching.undo(DqAction.sole.id)
    assert_nil c.reload.dq_recommendation
  end

  test "new on a plant claim proposes a pending plant" do
    c = Candidate.create!(source: @page, kind: "facility", status: "needs_review", quote: "NC State PULSTAR, docket 05000297",
      payload: { "name" => "PULSTAR Reactor", "nrc_docket" => "05000297", "facility_type" => "research_reactor", "state" => "NC" },
      notes: "similar: North Anna")
    act({ id: c.id, action: "new", reason: "A research reactor, not North Anna" })
    assert results.sole["ok"], results.inspect
    plant = Facility.find(results.sole["created_ids"].sole)
    assert_equal [ "pending", "05000297" ], plant.values_at(:verification_status, :nrc_docket)
    assert_equal "new_record", DataQuality::Review.inbox_kind(c.reload)
    assert_includes OwnerInbox.new.sections["new_record"].map { |entry| entry.item.candidate_id }, c.id, "the plant is in Tosin's inbox"
  end

  test "a changed verdict is recorded, not taken for a repeat; the same verdict again is" do
    c = Candidate.create!(source: @page, kind: "organization", status: "needs_review", payload: { "name" => "Verdict Co" }, quote: "q")
    act({ id: c.id, action: "recommend", verdict: "approve", reason: "first" })
    act({ id: c.id, action: "recommend", verdict: "approve", reason: "again" })
    assert_equal 1, DqAction.count
    act({ id: c.id, action: "recommend", verdict: "reject", reason: "Not a company after all" })
    assert results.sole["ok"], results.inspect
    assert_equal [ "reject", "Not a company after all" ], c.reload.values_at(:dq_recommendation, :dq_reason)
    assert_equal 2, DqAction.count
  end

  test "rolling back the recommend migration refuses while verdicts are recorded" do
    c = claim("Rollback Co")
    act({ id: c.id, action: "recommend", verdict: "approve", reason: "r" })
    require Rails.root.join("db/migrate/20261027120000_allow_recommend_dq_actions")
    assert_raises(ActiveRecord::IrreversibleMigration) { AllowRecommendDqActions.new.tap { |m| m.verbose = false }.migrate(:down) }
  end

  test "a claim held by its source reaches Tosin once Data Quality approves it" do
    pending = give_sourced_role(Organization.create!(name: "Held Ceramics Co", verification_status: "pending"))
    # An earlier, decided batch first, so this one isn't the source's first.
    CrawlRun.create!(source_kind: "dummy", stage: "crawl", status: "succeeded", started_at: 2.days.ago)
      .then { |first| Candidate.create!(source: @page, crawl_run: first, kind: "organization", payload: { "name" => "x" }, quote: "q", status: "rejected") }
    run = CrawlRun.create!(source_kind: "dummy", stage: "crawl", status: "succeeded", started_at: 1.day.ago)
    held = Candidate.create!(source: @page, crawl_run: run, kind: "organization", status: "needs_review", quote: "Licensee: Holtec.",
      payload: { "name" => "Held Ceramics Co" }, subject_type: "Organization", subject_id: pending.id, proposed_subject: true,
      ai_recommendation: "needs_review", notes: "Check they're nuclear energy work")
    original = DataQuality::Recommendations.method(:source_hold?)
    DataQuality::Recommendations.define_singleton_method(:source_hold?) { |_candidate| true }
    assert_equal "dq", DataQuality::Review.inbox_kind(held)
    act({ id: held.id, action: "recommend", verdict: "approve", reason: "The award is for advanced reactor systems" })
    assert_equal "new_record", DataQuality::Review.inbox_kind(held.reload)
  ensure
    DataQuality::Recommendations.define_singleton_method(:source_hold?, original) if original
  end

  test "a first-batch claim reaches Tosin once Data Quality approves it" do
    run = CrawlRun.create!(source_kind: "dummy", stage: "crawl", status: "succeeded", started_at: 1.day.ago)
    pending = give_sourced_role(Organization.create!(name: "First Batch Reactor Co", verification_status: "pending"))
    first = Candidate.create!(source: @page, crawl_run: run, kind: "organization", status: "matched", quote: "Licensee: Holtec.",
      payload: { "name" => "First Batch Reactor Co" }, subject_type: "Organization", subject_id: pending.id, proposed_subject: true,
      ai_recommendation: "recommend_publish", ai_source_sha256: "sha")
    assert_equal "dq", DataQuality::Review.inbox_kind(first)
    act({ id: first.id, action: "recommend", verdict: "approve", reason: "On the NRC list" })
    assert_equal "new_record", DataQuality::Review.inbox_kind(first.reload)
    inbox = OwnerInbox.new
    assert_includes inbox.sections["new_record"].map { |entry| entry.item.candidate_id }, first.id
    # A new company is a card (#1065): his Create on it publishes it, not Yes to all.
    assert_empty inbox.checked_items.map(&:candidate_id) & [ first.id ]
    outcome = CompanyCard.find(pending.id).create(by: "human:tosin")
    assert outcome.ok?, outcome.errors.inspect
    assert_equal "verified", pending.reload.verification_status
  end

  test "a first-batch claim with no checker verdict shows in Today once Data Quality approves it, with its own Create" do
    run = CrawlRun.create!(source_kind: "dummy", stage: "crawl", status: "succeeded", started_at: 1.day.ago)
    pending = give_sourced_role(Organization.create!(name: "No Verdict Reactor Co", verification_status: "pending"))
    c = Candidate.create!(source: @page, crawl_run: run, kind: "organization", status: "matched", quote: "Licensee: Holtec.",
      payload: { "name" => "No Verdict Reactor Co" }, subject_type: "Organization", subject_id: pending.id, proposed_subject: true)
    act({ id: c.id, action: "recommend", verdict: "approve", reason: "On the NRC list" })
    entry = OwnerInbox.new.sections["new_record"].find { |e| e.item.candidate_id == c.id }
    assert entry, "it's in Today"
    assert entry.checked, "Data Quality's first-hand approve counts (#608)"
  end

  test "Data Quality's own new plant shows in Today even from a source's first batch" do
    run = CrawlRun.create!(source_kind: "dummy", stage: "crawl", status: "succeeded", started_at: 1.day.ago)
    c = Candidate.create!(source: @page, crawl_run: run, kind: "facility", status: "needs_review", quote: "PULSTAR, docket 05000297",
      payload: { "name" => "PULSTAR First Batch", "nrc_docket" => "05000297" }, notes: "similar: North Anna")
    act({ id: c.id, action: "new", reason: "A research reactor" })
    assert_includes OwnerInbox.new.sections["new_record"].map { |e| e.item.candidate_id }, c.id
  end

  test "propose_role: a sourced role claim for a company, matched and verified like any claim; Undo takes it back" do
    Role.find_by(key: "reactor_vendor") || Role.create!(key: "reactor_vendor", name: "Reactor vendor")
    act({ action: "propose_role", target: @holtec.id, role: "reactor_vendor", quote: "Holtec designs the SMR-300.",
      source_url: "https://holtecinternational.com/smr", reason: "Holtec's own page" },
      { action: "propose_role", target: @holtec.id, role: "nonsense", quote: "q", source_url: "https://example.com", reason: "r" },
      { action: "propose_role", target: @holtec.id, role: "reactor_vendor", quote: "", source_url: "https://example.com", reason: "r" })
    assert results.first["ok"], results.inspect
    assert_match "isn't a role", results.second["error"]
    assert_match "give the quote", results.third["error"]
    claim = Candidate.find(results.first["id"])
    assert_equal [ "organization_role", "new", "reactor_vendor", "Holtec International" ],
      [ claim.kind, claim.status, claim.payload["role"], claim.payload.dig("organization", "name") ]
    assert_equal "https://holtecinternational.com/smr", claim.source.url

    assert_nil DataQuality::Matching.undo(DqAction.sole.id)
    assert_equal "rejected", claim.reload.status
  end

  test "propose_technology: a sourced technology claim for a company; an unknown key is refused; Undo takes it back" do
    Technology.find_by(key: "microreactor") || Technology.create!(key: "microreactor", name: "Microreactor")
    row = { action: "propose_technology", target: @holtec.id, technology: "microreactor", quote: "Each reactor makes 10 MW of electricity.",
      source_url: "https://holtecinternational.com/micro", reason: "One reactor is 10 MWe" }
    act(row, row.merge(technology: "nonsense"), row.merge(quote: ""))
    assert results.first["ok"], results.inspect
    assert_match "isn't a technology", results.second["error"]
    assert_match "give the quote", results.third["error"]
    claim = Candidate.find(results.first["id"])
    assert_equal [ "organization_technology", "new", "microreactor", "Holtec International" ],
      [ claim.kind, claim.status, claim.payload["technology"], claim.payload.dig("organization", "name") ]
    assert_empty @holtec.technologies.to_a, "only a claim: nothing is written until Tosin's yes"

    assert_nil DataQuality::Matching.undo(DqAction.sole.id)
    assert_equal "rejected", claim.reload.status
  end

  test "propose_role: a retry is answered before the cap; Undo refuses after a reopen or when another source supports the role" do
    Role.find_by(key: "reactor_vendor") || Role.create!(key: "reactor_vendor", name: "Reactor vendor")
    row = { action: "propose_role", target: @holtec.id, role: "reactor_vendor", quote: "Holtec designs the SMR-300.",
      source_url: "https://holtecinternational.com/smr", reason: "Holtec's own page", request_key: "role-1" }
    act(row)
    first = results.sole["id"]
    DataQuality::Matching::DAILY_ROLES.times { |i| DqAction.create!(candidate: claim("Cap #{i}"), action: "propose_role", reason: "r", before: {}, by: DataQuality::Matching::BY) }
    act(row)
    assert_equal [ true, first ], results.sole.values_at("ok", "id"), "a retry, not a limit error"

    claim = Candidate.find(first)
    claim.update_columns(reopenings: [ { "by" => "human:tosin" } ])
    assert_match "decided since", DataQuality::Matching.undo(DqAction.find_by!(request_key: "role-1").id)
  end

  # Nucleon Power's components category, 2 Jan 2027.
  test "what Data Quality proposed and undid can be proposed again, with only the new quote; a person's no stays" do
    Role.find_by(key: "reactor_vendor") || Role.create!(key: "reactor_vendor", name: "Reactor vendor")
    Technology.find_by(key: "microreactor") || Technology.create!(key: "microreactor", name: "Microreactors")
    other = Organization.create!(name: "Fresh Fission", verification_status: "verified", verified_by: "human:tosin")
    other.aliases.create!(alias: "Fresh Fission")
    page = Source.create!(url: "https://holtecinternational.com/smr", source_kind: "dummy", crawl_status: "ok", content_sha256: "smr", content_text: "Old quote. New quote.")
    base = { target: @holtec.id, source_url: page.url, reason: "Holtec's own page" }
    rematch = -> { DataQuality::Stages::Match.call(plugin: DummyPlugin.new) }

    [ { action: "propose_role", role: "reactor_vendor" }, { action: "propose_technology", technology: "microreactor" },
      { action: "propose_link", other: other.id, relationship_type: "supplies" } ].each do |what|
      propose = ->(quote) { act(base.merge(what, quote:)); assert results.sole["ok"], results.inspect; rematch.(); Candidate.find(results.sole["id"]) }
      undo = ->(claim) { DataQuality::Matching.undo(DqAction.find_by!(candidate: claim).id) }
      first = propose.("Old quote.")
      fact = first.subject_type.constantize.find(first.subject_id)
      assert_nil undo.(first)
      assert fact.reload.rejected?

      again = propose.("New quote.")
      assert_equal [ "matched", fact.id, true ], again.values_at(:status, :subject_id, :proposed_subject), again.notes
      assert_equal [ "pending", [ "New quote." ] ], [ fact.reload.verification_status, fact.evidence.reload.pluck(:quote) ]
      assert_equal %w[rejected pending], fact.verification_events.order(:id).last(2).map(&:to_status)

      assert_nil undo.(again), "and undone again"
      assert fact.reload.rejected?
      third = propose.("New quote.")
      assert DataQuality::Review.reject([ third.id ], by: "human:tosin", reason: "No").sole.errors.empty?
      assert_equal [ "rejected", "human:tosin" ], fact.reload.values_at(:verification_status, :verified_by)
      assert_not_equal "matched", propose.("New quote.").status
      assert_equal [ "rejected", "human:tosin" ], fact.reload.values_at(:verification_status, :verified_by)
    end
  end

  test "proposing again keeps a quote a person gave, and the history names the one it took away" do
    Role.find_by(key: "reactor_vendor") || Role.create!(key: "reactor_vendor", name: "Reactor vendor")
    page = Source.create!(url: "https://holtecinternational.com/smr", source_kind: "dummy", crawl_status: "ok", content_sha256: "smr", content_text: "Old quote. New quote.")
    row = { action: "propose_role", role: "reactor_vendor", target: @holtec.id, source_url: page.url, reason: "Holtec's own page" }
    act(row.merge(quote: "Old quote."))
    DataQuality::Stages::Match.call(plugin: DummyPlugin.new)
    fact = OrganizationRole.find(Candidate.find(results.sole["id"]).subject_id)
    Evidence.create!(subject: fact, source: @page, quote: "Licensee: Holtec.", found_by: "human")
    assert_nil DataQuality::Matching.undo(DqAction.sole.id)
    act(row.merge(quote: "New quote."))
    DataQuality::Stages::Match.call(plugin: DummyPlugin.new)

    assert_equal [ "Licensee: Holtec.", "New quote." ], fact.reload.evidence.pluck(:quote).sort
    assert_equal [ "#{page.url}: Old quote.", nil ], fact.verification_events.order(:id).last.changed_values["evidence"]
  end

  test "a new proposal decided or undone after match read it stays as it was decided, and the fact stays closed" do
    Role.find_by(key: "reactor_vendor") || Role.create!(key: "reactor_vendor", name: "Reactor vendor")
    page = Source.create!(url: "https://holtecinternational.com/smr", source_kind: "dummy", crawl_status: "ok", content_sha256: "smr", content_text: "Old quote. New quote.")
    row = { action: "propose_role", role: "reactor_vendor", target: @holtec.id, source_url: page.url, reason: "Holtec's own page" }
    act(row.merge(quote: "Old quote."))
    DataQuality::Stages::Match.call(plugin: DummyPlugin.new)
    fact = OrganizationRole.find(Candidate.find(results.sole["id"]).subject_id)
    assert_nil DataQuality::Matching.undo(DqAction.sole.id)

    { "human:tosin" => ->(id) { DataQuality::Review.reject([ id ], by: "human:tosin", reason: "No") },
      "agent:data-quality" => ->(id) { DataQuality::Matching.undo(DqAction.find_by!(candidate_id: id).id) } }.each do |by, decide|
      act(row.merge(quote: "New quote."))
      read = Candidate.find(results.sole["id"])
      decide.(read.id)
      stage = DataQuality::Stages::Match.new(plugin: DummyPlugin.new)
      stage.instance_variable_set(:@stats, Hash.new(0))
      stage.send(:match, read)
      assert_equal [ "rejected", by, nil ], Candidate.find(read.id).values_at(:status, :reviewed_by, :subject_id)
      assert fact.reload.rejected?
    end
  end

  test "only Data Quality's own undo is put back: not the checker's no, nor for a crawler's claim" do
    role = Role.find_by(key: "reactor_vendor") || Role.create!(key: "reactor_vendor", name: "Reactor vendor")
    fact = OrganizationRole.create!(organization: @holtec, role:)
    fact.reject!(by: "agent:verifier/test", reason: "Not stated")
    reopen = -> { Directory::UndoneProposal.reopen(type: "OrganizationRole", id: fact.id, reason: "again") }
    assert_not reopen.()
    assert_raises(ActiveRecord::RecordInvalid) { fact.update!(verification_status: "pending", verified_by: "agent:data-quality", verified_at: nil, decided_by: "agent:data-quality") }

    fact = OrganizationRole.create!(organization: Organization.create!(name: "Fresh Fission"), role:)
    fact.reject!(by: "agent:data-quality", reason: "Data Quality undid propose_role")
    page = Source.create!(url: "https://example.com/fresh", source_kind: "dummy", crawl_status: "ok", content_sha256: "f", content_text: "Fresh Fission designs reactors.")
    Candidate.create!(source: page, kind: "organization_role", status: "new", quote: "Fresh Fission designs reactors.",
      payload: { "organization" => { "name" => "Fresh Fission" }, "role" => "reactor_vendor" })
    DataQuality::Stages::Match.call(plugin: DummyPlugin.new)
    assert fact.reload.rejected?
    assert reopen.()
  end

  test "new takes a company claim out of a wrong match into its own new company; Undo puts it back" do
    power = Organization.create!(name: "Standard Power", verification_status: "verified", verified_by: "human:tosin")
    wrong = Candidate.create!(source: @page, kind: "organization", status: "matched", quote: "Licensee: Fresh Fission LLC.",
      payload: { "name" => "Standard Nuclear, Inc." }, subject_type: "Organization", subject_id: power.id, notes: "Matched by brand")
    act({ id: wrong.id, action: "new", reason: "A TRISO fuel maker, not the data center developer" })
    assert results.sole["ok"], results.inspect
    made = Organization.find(results.sole["created_ids"].sole)
    assert_equal [ "Standard Nuclear, Inc.", "pending" ], made.values_at(:name, :verification_status)
    assert_equal made.id, wrong.reload.subject_id
    assert_nil DataQuality::Matching.undo(DqAction.sole.id)
    assert_equal power.id, wrong.reload.subject_id
    assert_equal "rejected", made.reload.verification_status
  end

  test "Undo of new on a wrong match refuses when the original company was merged away since" do
    power = Organization.create!(name: "Standard Power", verification_status: "verified", verified_by: "human:tosin")
    wrong = Candidate.create!(source: @page, kind: "organization", status: "matched", quote: "Licensee: Fresh Fission LLC.",
      payload: { "name" => "Standard Nuclear, Inc." }, subject_type: "Organization", subject_id: power.id)
    act({ id: wrong.id, action: "new", reason: "A fuel maker" })
    made = Organization.find(results.sole["created_ids"].sole)
    power.update_columns(verification_status: "unpublished")
    assert_match "merged or taken off", DataQuality::Matching.undo(DqAction.sole.id)
    assert_equal made.id, wrong.reload.subject_id
    assert_equal "pending", made.reload.verification_status
  end

  test "a proposal citing a page with nothing stored stores it in a job before match and verify run (#934)" do
    quote = "Holtec International is headquartered in Camden, New Jersey."
    rows = ->(url) { [ { action: "propose_fields", target: @holtec.id, fields: { hq_city: "Camden" }, quote:, source_url: url, reason: "Their about page" } ] }

    freeze_time do
      act(*rows.("https://holtec.example/about"))
      page = Source.find_by!(url: "https://holtec.example/about")
      assert_enqueued_with(job: DataQuality::ProposalPagesJob, args: [ [ page.id ], [ "web_page" ] ])
      # Not now: only the backstop, once the wait is over (Copilot).
      runs = enqueued_jobs.select { |job| job["job_class"] == "DataQuality::RunJob" }
      assert_equal [ (DataQuality::ProposalPages::WAIT + 5.minutes).from_now.to_f ], runs.map { |job| job["scheduled_at"].then { |at| Time.zone.parse(at.to_s).to_f } }
    end
    page = Source.find_by!(url: "https://holtec.example/about")
    assert_equal "web_page", page.source_kind

    # Once it's stored and holds the quote, the next proposal on it is verified at once.
    clear_enqueued_jobs
    page.update!(content_text: "<p>#{quote}</p>", content_sha256: "s", crawl_status: "ok")
    act(*rows.(page.url))
    assert results.first["ok"], results.inspect
    assert_no_enqueued_jobs(only: DataQuality::ProposalPagesJob)
    assert_enqueued_with(job: DataQuality::RunJob, args: [ "web_page", { only: %w[match verify] } ])
  end

  test "a retry by request_key still has its page stored and then verified (Copilot, #934)" do
    row = { action: "propose_fields", target: @holtec.id, fields: { hq_city: "Camden" }, quote: "In Camden.",
            source_url: "https://holtec.example/about", reason: "r", request_key: "dq-934-1" }
    act(row)
    clear_enqueued_jobs
    act(row)

    assert_equal 1, Candidate.where(source: Source.find_by!(url: row[:source_url])).count, "the same claim"
    assert_enqueued_with(job: DataQuality::ProposalPagesJob, args: [ [ Source.find_by!(url: row[:source_url]).id ], [ "web_page" ] ])
  end

  test "a page that blocks fetching stays unstored, so its claim goes to review as before (#934)" do
    stub_request(:get, "https://holtec.example/robots.txt").to_return(status: 404)
    stub_request(:get, "https://holtec.example/about").to_return(status: 403, body: "Access Denied")
    act({ action: "propose_fields", target: @holtec.id, fields: { hq_city: "Camden" }, quote: "In Camden.", source_url: "https://holtec.example/about", reason: "r" })
    page = Source.find_by!(url: "https://holtec.example/about")

    DataQuality::ProposalPages.store([ page.id ], fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { }))

    assert_equal [ "blocked", nil ], page.reload.values_at(:crawl_status, :content_text)
    claim = Candidate.find(results.first["id"])
    run = CrawlRun.create!(stage: "verify", source_kind: "web_page", status: "running", started_at: Time.current)
    verdict = DataQuality::Verifiers::Agent.new.verdicts([ claim ], run:, plugin: DataQuality::Plugins::WebPage.new).fetch(claim.id)
    assert_equal DataQuality::Verifiers::Agent::NOTHING_STORED, verdict
  end

  test "propose_fields: sourced values for a published company become one company claim, a Change for Tosin; bad fields are refused" do
    @page.update!(content_text: "Holtec International is headquartered in Camden, New Jersey.")
    act({ action: "propose_fields", target: @holtec.id, fields: { hq_city: "Camden", hq_state: "NJ", short_description: "Spent fuel storage and SMR design" },
      quote: "Holtec International is headquartered in Camden, New Jersey.", source_url: @page.url, reason: "Their own about page" },
      { action: "propose_fields", target: @holtec.id, fields: { name: "Other" }, quote: "Other", source_url: @page.url, reason: "r" },
      { action: "propose_fields", target: @holtec.id, fields: { short_description: "x" * 41 }, quote: "q", source_url: @page.url, reason: "r" })
    assert results.first["ok"], results.inspect
    assert_match "Holtec International is published; its name can't be proposed this way", results.second["error"], "only a pending company's name (#1000)"
    assert_match "40 characters at most", results.third["error"]
    claim = Candidate.find(results.first["id"])
    assert_equal({ "name" => "Holtec International", "hq_city" => "Camden", "hq_state" => "NJ", "short_description" => "Spent fuel storage and SMR design" }, claim.payload)
    DataQuality::Stages::Match.call(plugin: DummyPlugin.new)
    assert_equal [ "Organization", @holtec.id ], claim.reload.values_at(:subject_type, :subject_id), claim.notes
    assert_equal "change", DataQuality::Review.inbox_kind(claim)
    assert_nil @holtec.reload.hq_city, "nothing written until Tosin's Yes"
    assert_nil DataQuality::Matching.undo(DqAction.sole.id)
    assert_equal "rejected", claim.reload.status
    act({ action: "propose_fields", target: @holtec.id, fields: { website: "javascript:alert(1)" }, quote: "q", source_url: @page.url, reason: "r" },
      { action: "propose_fields", target: @holtec.id, fields: { description: "x" * 2001 }, quote: "q", source_url: @page.url, reason: "r" })
    assert_match "full https:// address", results.first["error"]
    assert_match "2000 characters at most", results.second["error"]
  end

  test "propose_fields takes a ticker with its exchange, together, in their formats (#874)" do
    @page.update!(content_text: "Holtec International: Trading Symbol HOLT, Name of each exchange: NYSE.")
    quote = "Holtec International: Trading Symbol HOLT, Name of each exchange: NYSE."
    act({ action: "propose_fields", target: @holtec.id, fields: { ticker: "HOLT", exchange: "NYSE" }, quote:, source_url: @page.url, reason: "Its 10-K cover" },
      { action: "propose_fields", target: @holtec.id, fields: { ticker: "HOLT" }, quote:, source_url: @page.url, reason: "r" },
      { action: "propose_fields", target: @holtec.id, fields: { exchange: "NYSE" }, quote:, source_url: @page.url, reason: "r" },
      { action: "propose_fields", target: @holtec.id, fields: { ticker: "holt", exchange: "NYSE" }, quote:, source_url: @page.url, reason: "r" },
      { action: "propose_fields", target: @holtec.id, fields: { ticker: "HOLT", exchange: "the big board 123" }, quote:, source_url: @page.url, reason: "r" },
      { action: "propose_fields", target: @holtec.id, fields: { ticker: "HOLT", exchange: "NYSE" }, quote: "Holtec International is headquartered in Camden.", source_url: @page.url, reason: "r" },
      { action: "propose_fields", target: @holtec.id, fields: { ticker: "HOLT", exchange: "NASDAQ" }, quote:, source_url: @page.url, reason: "r" },
      { action: "propose_fields", target: @holtec.id, fields: { ticker: "HOL", exchange: "NYSE" }, quote:, source_url: @page.url, reason: "r" })
    assert results.first["ok"], results.inspect
    assert_equal({ "name" => "Holtec International", "ticker" => "HOLT", "exchange" => "NYSE" }.except("name"), Candidate.find(results.first["id"]).payload.slice("ticker", "exchange"))
    assert_match "go together", results.second["error"]
    assert_match "go together", results.third["error"]
    assert_match "capital letters or digits", results.fourth["error"]
    assert_match "short name", results.fifth["error"]
    assert_match "must contain the ticker HOLT", results[5]["error"], "a ticker can't ride on an unrelated quote"
    assert_match "must name the exchange (NASDAQ)", results[6]["error"], "the quote says NYSE, not NASDAQ"
    assert_match "must contain the ticker HOL", results[7]["error"], "HOL isn't HOLT: whole word"
  end

  test "propose_fields takes a country (two capital letters) and a legal name" do
    act({ action: "propose_fields", target: @holtec.id, fields: { country_code: "US", legal_name: "Holtec International Corporation" },
      quote: "Licensee: Holtec.", source_url: @page.url, reason: "10-K cover" },
      { action: "propose_fields", target: @holtec.id, fields: { country_code: "Canada" }, quote: "q", source_url: @page.url, reason: "r" })
    assert results.first["ok"], results.inspect
    assert_equal "US", Candidate.find(results.first["id"]).payload["country_code"]
    assert_match "two capital letters", results.second["error"]
  end

  test "propose_fields takes a short name (#909): 30 characters at most, stated in the quote" do
    quote = "Holtec International (HI) designs and builds spent fuel storage."
    @page.update!(content_text: quote)
    act({ action: "propose_fields", target: @holtec.id, fields: { short_name: "HI" }, quote:, source_url: @page.url, reason: "Their about page" },
      { action: "propose_fields", target: @holtec.id, fields: { short_name: "H" * 31 }, quote: "H" * 31, source_url: @page.url, reason: "r" },
      { action: "propose_fields", target: @holtec.id, fields: { short_name: "H" * 30 }, quote: "Also known as #{"H" * 30}.", source_url: @page.url, reason: "r" },
      { action: "propose_fields", target: @holtec.id, fields: { short_name: "Holt" }, quote:, source_url: @page.url, reason: "r" })
    assert results.first["ok"], results.inspect
    assert_match "30 characters at most", results.second["error"]
    assert results.third["ok"], "exactly 30 is allowed: #{results.third.inspect}"
    assert_match "must contain the short name Holt", results.fourth["error"], "Holtec isn't Holt: whole word"
    claim = Candidate.find(results.first["id"])
    assert_equal "HI", claim.payload["short_name"]
    DataQuality::Stages::Match.call(plugin: DummyPlugin.new)
    assert_equal [ "Organization", @holtec.id ], claim.reload.values_at(:subject_type, :subject_id), claim.notes
    assert_equal "change", DataQuality::Review.inbox_kind(claim)
    assert DataQuality::Review.approve([ claim.id ], by: "human:tosin").sole.ok?
    assert_equal "HI", @holtec.reload.short_name
  end

  test "propose_link: a sourced link between two companies becomes a link claim, decided like any other; undo closes it" do
    westinghouse = Organization.create!(name: "Westinghouse Electric Company", verification_status: "verified", verified_by: "human:tosin")
    @page.update!(content_text: "Holtec International holds a 49% interest in Westinghouse Electric Company.")
    act({ action: "propose_link", target: @holtec.id, other: westinghouse.id, relationship_type: "invests_in", description: "49% interest",
      quote: "Holtec International holds a 49% interest in Westinghouse Electric Company.", source_url: @page.url, reason: "their release" },
      { action: "propose_link", target: @holtec.id, other: westinghouse.id, relationship_type: "owns", quote: "q", source_url: @page.url, reason: "r" },
      { action: "propose_link", target: @holtec.id, other: @holtec.id, relationship_type: "funds", quote: "q", source_url: @page.url, reason: "r" })
    assert results.first["ok"], results.inspect
    assert_match "relationship_type must be one of", results.second["error"]
    assert_match "linked to itself", results.third["error"]
    claim = Candidate.find(results.first["id"])
    assert_equal [ "relationship", "Holtec International", "Westinghouse Electric Company", "invests_in", "49% interest" ],
      [ claim.kind, claim.payload.dig("from_organization", "name"), claim.payload.dig("to_organization", "name"), claim.payload["relationship_type"], claim.payload["description"] ]
    DataQuality::Stages::Match.call(plugin: DummyPlugin.new)
    assert claim.reload.subject_id, claim.notes
    assert_nil DataQuality::Matching.undo(DqAction.sole.id)
    assert_equal "rejected", claim.reload.status
  end

  test "propose_fields: a blank filled with Data Quality's approve goes through Yes to all; a changed value stays Tosin's own; a list of fields is refused" do
    @holtec.update!(verified_by: "human:tosin", description: "Spent fuel storage.")
    Evidence.create!(subject: @holtec, source: @page, quote: "Licensee: Holtec.", found_by: "human")
    @page.update!(content_text: "Holtec International is headquartered in Camden, New Jersey. Holtec builds reactors.")
    act({ action: "propose_fields", target: @holtec.id, fields: [ "hq_city" ], quote: "q", source_url: @page.url, reason: "r" })
    assert_match "give fields", results.sole["error"]

    act({ action: "propose_fields", target: @holtec.id, fields: { hq_city: "Camden" }, quote: "Holtec International is headquartered in Camden, New Jersey.",
      source_url: @page.url, reason: "Their page" },
      { action: "propose_fields", target: @holtec.id, fields: { description: "Holtec builds reactors." }, quote: "Holtec builds reactors.",
        source_url: @page.url, reason: "Their page" })
    fill, change = results.map { |r| Candidate.find(r["id"]) }
    DataQuality::Stages::Match.call(plugin: DummyPlugin.new)
    [ fill, change ].each { |c| act({ id: c.id, action: "recommend", verdict: "approve", reason: "On their page" }) }

    inbox = OwnerInbox.new
    assert_equal [ fill.id ], inbox.checked.map { |entry| entry.item.candidate_id }, "only the blank fill joins the one button"
    result = DataQuality::Recommendations.accept(inbox.checked_items, by: "human:tosin", first_hand: true).sole
    assert result.ok?, result.errors.inspect
    assert_equal [ "Camden", "Spent fuel storage." ], @holtec.reload.values_at(:hq_city, :description)
  end

  test "propose_fields: an SEC CIK, from an sec.gov page only, padded to 10 digits, never one another company has" do
    edgar = Source.create!(url: "https://www.sec.gov/cgi-bin/browse-edgar?action=getcompany&CIK=0001018724", source_kind: "dummy", crawl_status: "ok",
      content_sha256: "e", content_text: "Holtec International CIK#: 1018724")
    Organization.create!(name: "Other Filer", sec_cik: "0000320193", verification_status: "verified", verified_by: "human:tosin")
    act({ action: "propose_fields", target: @holtec.id, fields: { sec_cik: "1018724" }, quote: "q", source_url: @page.url, reason: "r" },
      { action: "propose_fields", target: @holtec.id, fields: { sec_cik: "12345678901" }, quote: "q", source_url: edgar.url, reason: "r" },
      { action: "propose_fields", target: @holtec.id, fields: { sec_cik: "320193" }, quote: "q", source_url: edgar.url, reason: "r" },
      { action: "propose_fields", target: @holtec.id, fields: { sec_cik: "1018724" }, quote: "Holtec International CIK#: 1018724", source_url: edgar.url, reason: "EDGAR" })
    assert_match "sec.gov (EDGAR)", results.first["error"]
    assert_match "up to 10 digits", results.second["error"]
    assert_match "already Other Filer's", results.third["error"]
    assert results.fourth["ok"], results.inspect
    claim = Candidate.find(results.fourth["id"])
    assert_equal "0001018724", claim.payload["sec_cik"]
    DataQuality::Stages::Match.call(plugin: DummyPlugin.new)
    assert_equal [ "Organization", @holtec.id ], claim.reload.values_at(:subject_type, :subject_id), claim.notes
    assert_equal "change", DataQuality::Review.inbox_kind(claim)
    assert DataQuality::Review.approve([ claim.id ], by: "human:tosin").sole.ok?
    assert_equal "0001018724", @holtec.reload.sec_cik

    # Taken by another company before matching: it goes to review, never to that company.
    act({ action: "propose_fields", target: @holtec.id, fields: { sec_cik: "1018725" }, quote: "Holtec International CIK#: 1018724",
      source_url: "  #{edgar.url} ", reason: "EDGAR" })
    assert results.sole["ok"], results.inspect
    late = Candidate.find(results.sole["id"])
    Organization.create!(name: "Late Filer", sec_cik: "0001018725", verification_status: "verified", verified_by: "human:tosin")
    DataQuality::Stages::Match.call(plugin: DummyPlugin.new)
    assert_nil late.reload.subject_id
    assert_match "but it matches Late Filer (by SEC CIK)", late.notes
  end

  test "propose_fields and propose_link take a company's slug, a former slug or its page's address, not only an id" do
    westinghouse = Organization.create!(name: "Westinghouse Electric Company", slug: "wec-test", verification_status: "verified", verified_by: "human:tosin")
    FormerSlug.create!(sluggable: westinghouse, slug: "wec-old")
    @page.update!(content_text: "Holtec International holds a 49% interest in Westinghouse Electric Company. Holtec is in Camden.")
    act({ action: "propose_fields", target: "https://nuclear-directory.org/companies/#{@holtec.slug}", fields: { hq_city: "Camden" },
          quote: "Holtec is in Camden.", source_url: @page.url, reason: "their page" },
      { action: "propose_link", target: @holtec.slug, other: "wec-old", relationship_type: "invests_in",
        quote: "Holtec International holds a 49% interest in Westinghouse Electric Company.", source_url: @page.url, reason: "their release" },
      { action: "propose_link", target: @holtec.slug, other: "https://nuclear-directory.org/companies/nobody", relationship_type: "funds",
        quote: "q", source_url: @page.url, reason: "r" })
    assert results.first["ok"], results.inspect
    assert results.second["ok"], results.inspect
    assert_equal [ @holtec.id ] * 2, DqAction.order(:id).pluck(:target_id)
    assert_equal "Westinghouse Electric Company", Candidate.find(results.second["id"]).payload.dig("to_organization", "name"), "the former slug found it"
    assert_match 'no open company "nobody"', results.third["error"]
  end

  test "after a real merge, the merged company's slug and page address find the company it went into; its id doesn't (Copilot)" do
    gone = Organization.create!(name: "Holtec Old Name", slug: "holtec-old-name", verification_status: "verified", verified_by: "human:tosin")
    Directory::FactWriter.merge_organization(from_id: gone.id, into_id: @holtec.id, by: "human:tosin", reason: "same company")
    @page.update!(content_text: "Holtec is in Camden.")
    act({ action: "propose_fields", target: "https://nuclear-directory.org/companies/holtec-old-name", fields: { hq_city: "Camden" },
          quote: "Holtec is in Camden.", source_url: @page.url, reason: "their page" },
      { action: "propose_fields", target: gone.id, fields: { hq_city: "Camden" }, quote: "Holtec is in Camden.", source_url: @page.url, reason: "r" })
    assert results.first["ok"], results.inspect
    assert_equal @holtec.id, DqAction.sole.target_id
    assert_match "no open company", results.second["error"]
  end
end
