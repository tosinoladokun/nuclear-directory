require "test_helper"

# Today as Tosin's inbox (#548): what's new, changes to his decisions, a
# week of decisions with Undo for a No, and nothing Data Quality settles.
class Admin::InboxTest < ActionDispatch::IntegrationTest
  setup do
    sign_in_as users(:admin)
    # The claims quote "q", which the page's stored text contains (Yes to all checks it).
    @page = Source.create!(url: "https://www.nrc.gov/test/inbox.html", source_kind: "dummy", crawl_status: "ok", content_sha256: "sha", content_text: "q")
    first = CrawlRun.create!(source_kind: "dummy", stage: "crawl", status: "succeeded", started_at: 2.days.ago)
    Candidate.create!(source: @page, crawl_run: first, kind: "organization", payload: { "name" => "x" }, quote: "q", status: "rejected")
    @run = CrawlRun.create!(source_kind: "dummy", stage: "crawl", status: "succeeded", started_at: 1.day.ago)
    @new_co = give_sourced_role(Organization.create!(name: "Bluefield Fission", verification_status: "pending"))
    @create = claim({ "name" => "Bluefield Fission", "hq_city" => "Austin", "hq_state" => "TX" }, subject: @new_co, proposed_subject: true)
    @decided = Organization.create!(name: "Rockville Nuclear", hq_city: "Bethesda", verification_status: "verified", verified_by: "human:tosin")
    @decided.aliases.create!(alias: "Rockville Nuclear")
    @change = claim({ "name" => "Rockville Nuclear", "hq_city" => "Rockville" }, subject: @decided)
    @settle = Candidate.create!(source: @page, crawl_run: @run, kind: "organization", payload: { "name" => "Who Knows Co" }, quote: "q",
      status: "needs_review", notes: %(no exact match for "Who Knows Co"))
  end

  def claim(payload, subject:, **options)
    Candidate.create!(source: @page, crawl_run: @run, kind: "organization", payload:, quote: "q", status: "matched",
      subject_type: "Organization", subject_id: subject.id, ai_recommendation: "recommend_publish", ai_source_sha256: "sha", **options)
  end

  test "Today shows what's new and changes to his decisions, never Data Quality's to settle" do
    get admin_inbox_path
    assert_response :success
    # Its two claims, plus the fixtures' pending records with no open claim.
    total = 2 + OwnerInbox.new.records.size
    assert_select "p", /#{total} to decide\. Nothing goes live until you say yes\./
    assert_select "#inbox-item-#{@create.id} h3", "Bluefield Fission"
    assert_select "#inbox-item-#{@create.id}", /Austin, TX/
    assert_select "#inbox-item-#{@create.id} button", "Create"
    assert_select "#inbox-item-#{@change.id}", /Rockville Nuclear · Headquarters city:\s*Bethesda\s*→\s*Rockville/
    assert_select "#inbox-item-#{@change.id} button", /Keep what I decided/
    assert_select "#inbox-item-#{@settle.id}", 0
    assert_select "nav a[href=?]", admin_inbox_path, text: /Today\s*#{total}/
  end

  test "Today says how many facts wait for Data Quality, each once, even when nothing is left to decide" do
    get admin_inbox_path
    assert_select "#with-data-quality", "1 fact is waiting for Data Quality."

    # The same company fact from two pages is one; a trade-press lead isn't counted.
    held = Organization.create!(name: "Held Power", verification_status: "verified", verified_by: "human:tosin")
    other = Source.create!(url: "https://www.nrc.gov/test/other.html", source_kind: "dummy", crawl_status: "ok", content_sha256: "sha", content_text: "q")
    copy = claim({ "name" => "Held Power", "description" => "Makes nuclear pumps." }, subject: held) # Joy hasn't answered about it yet
    copy.dup.update!(source: other)
    Candidate.create!(source: @page, crawl_run: @run, kind: "organization", payload: { "name" => "Lead Co", "lead" => true }, quote: "q", status: "needs_review")
    # Never his to see, so not counted: no value changes, Data Quality said no, or the same fact was turned down before.
    claim({ "name" => "Rockville Nuclear", "hq_city" => "Bethesda" }, subject: @decided)
    unmatched = lambda do |name, **options|
      Candidate.create!(source: @page, crawl_run: @run, kind: "organization", payload: { "name" => name }, quote: "q", status: "needs_review", **options)
    end
    DataQuality::Recommendations.record("#{unmatched.call("Refused Co").id} reject: out of scope", by: "human:dq")
    unmatched.call("Repeated Co", status: "rejected")
    unmatched.call("Repeated Co")
    # One with no record yet, stated two nights running, is one.
    2.times { unmatched.call("Twice Told Co") }
    # So is a field split from two pages' claims, though each names its own (Copilot).
    [ @create, @change ].each { |from| Candidate.create!(source: @page, crawl_run: @run, kind: "organization", quote: "q", status: "needs_review",
      payload: { "name" => "Split Co", "hq_city" => "Reno", "field_of" => from.id.to_s }) }
    Candidate.where(id: [ @create.id, @change.id ]).update_all(status: "rejected")
    OwnerInbox.new.records.each { |fact| fact.type.constantize.find(fact.id).update_columns(verification_status: "rejected") }

    get admin_inbox_path
    assert_select "p", "Nothing to decide today."
    assert_select "#with-data-quality", "4 facts are waiting for Data Quality."

    Candidate.where(status: %w[new matched needs_review]).update_all(status: "rejected")
    get admin_inbox_path
    assert_select "#with-data-quality", 0
  end

  test "a refused Yes says why on its own row, in plain words, not only at the top (PM, 25 Nov)" do
    # A record that refuses the write: its own validation error, as a docketed plant refused an EIA plant ID.
    plant = Facility.create!(name: "Callaway", nrc_docket: "05000483", facility_type: "power_reactor",
      verification_status: "verified", verified_by: "human:tosin")
    refused = Candidate.create!(source: @page, crawl_run: @run, kind: "facility", payload: { "name" => "Callaway", "eia_plant_id" => "6153" },
      quote: "q", status: "matched", subject_type: "Facility", subject_id: plant.id, ai_recommendation: "recommend_publish", ai_source_sha256: "sha")

    post admin_inbox_decide_path(refused.id, "yes"), params: { ids: [ refused.id ] }
    assert_nil plant.reload.eia_plant_id
    assert_equal "Not done: EIA plant ID belongs on the site, not a unit.", flash[:alert], "no model prefix at the top either"
    follow_redirect!
    assert_select "#inbox-item-#{refused.id} [role=alert]", text: "Couldn't apply: EIA plant ID belongs on the site, not a unit."
    assert_select "#inbox-item-#{@change.id} [role=alert]", 0, "only the row he clicked"

    get admin_inbox_path
    assert_select "#inbox-item-#{refused.id} [role=alert]", 0, "gone on the next visit"
  end

  test "Create publishes; No says no and can be undone from Recently decided" do
    post admin_inbox_decide_path(@create.id, "yes"), params: { ids: [ @create.id ] }
    assert @new_co.reload.verified?
    post admin_inbox_decide_path(@change.id, "no"), params: { ids: [ @change.id ] }
    assert @change.reload.status_rejected?

    get admin_inbox_path
    assert_select "#recent-#{@change.id}", /Said no to Rockville Nuclear/
    post admin_inbox_undo_path, params: { token: flash[:undo] }
    assert_equal "matched", @change.reload.status, "back as it was before the No"
    assert_equal @decided.id, @change.subject_id
  end

  test "Recently decided names a created company by its name now, not the crawler's spelling (#1025)" do
    post admin_inbox_decide_path(@create.id, "yes"), params: { ids: [ @create.id ] }
    assert @new_co.reload.verified?
    # Data Quality's name proposal (#1000), checked and written: the company is live under the new name.
    @new_co.update!(name: "Bluefield Power")

    get admin_inbox_path
    assert_select "#recent-#{@create.id}", /Created Bluefield Power/
    assert_select "#recent-#{@create.id}", text: /Bluefield Fission/, count: 0
  end

  test "Data Quality's no shows on the row, the Yes asks first, and no bulk approve takes it (DQ, 12 Nov)" do
    DataQuality::Recommendations.record("#{@change.id} reject: Rockville is a branch office, not the HQ", by: "human:dq")
    get admin_inbox_path
    assert_select "#dq-no-#{@change.id}", /Data Quality says no:\s*Rockville is a branch office, not the HQ/
    assert_select "#inbox-item-#{@change.id} form button[data-turbo-confirm]", 1
    assert_select "#inbox-item-#{@create.id} [data-turbo-confirm]", 0
    assert_includes DataQuality::Review.safe_ids, @create.id, "eligible before Data Quality's no"
    DataQuality::Recommendations.record("#{@create.id} reject: not a company", by: "human:dq")
    assert_not_includes DataQuality::Review.safe_ids, @create.id, "Checks' Approve all leaves it"
    queued = DataQuality::Review.approve([ @create.id ], by: "human:tosin", only_recommended: true).sole
    assert_match "Data Quality says no", queued.errors.sole, "an Approve all queued before the no is refused under the lock"
    assert DataQuality::Review.approve([ @create.id ], by: "human:tosin").sole.ok?, "his own click still decides"
  end

  # A new plant, so there is something for Yes to all: a new company is a card (#1065), decided on it.
  def new_plant(name)
    plant = Facility.create!(name:, facility_type: "power_reactor", verification_status: "pending")
    Candidate.create!(source: @page, crawl_run: @run, kind: "facility", payload: { "name" => name }, quote: "q", status: "matched",
      subject_type: "Facility", subject_id: plant.id, proposed_subject: true, ai_recommendation: "recommend_publish", ai_source_sha256: "sha")
  end

  test "Yes to all takes only what Data Quality checked, each checked again" do
    first = new_plant("First Plant")
    DataQuality::Recommendations.record("#{first.id} approve: named on the NRC page", by: "human:dq")
    get admin_inbox_path
    assert_select ".nd-panel", 0, "one checked item needs no batch button"
    second = new_plant("Second Plant")
    DataQuality::Recommendations.record("#{second.id} approve: named on the NRC page\n#{@create.id} approve: named on the NRC page", by: "human:dq")
    get admin_inbox_path
    assert_select ".nd-panel", /Data Quality checked 2 of these 2\./, "the company's card isn't counted"
    assert_select "#inbox-item-#{second.id} .type-small", /“q”/, "a name-only plant shows its quote"
    shown = css_select("form[action='#{admin_inbox_yes_all_path}'] input[name=shown]").first["value"]
    DataQuality::Recommendations.record("#{second.id} approve: named on the NRC page again", by: "human:dq")
    post admin_inbox_yes_all_path, params: { shown: }
    assert_match "The list changed", flash[:alert], "a call changed after the page loaded"
    assert_not first.reload.status_merged?
    get admin_inbox_path
    shown = css_select("form[action='#{admin_inbox_yes_all_path}'] input[name=shown]").first["value"]
    post admin_inbox_yes_all_path, params: { shown: }
    assert first.reload.status_merged?
    assert second.reload.status_merged?
    assert_not @new_co.reload.verified?, "a card is never decided in bulk"
    assert_match "2 items live", flash[:notice]
  end

  test "Create on a company's card writes the other claims on it (one Create per company)" do
    site = claim({ "name" => "Bluefield Fission", "website" => "https://bluefield.example" }, subject: @new_co)
    get admin_inbox_path
    assert_select "#inbox-item-#{site.id}", 0, "on the company's card, not its own"
    shown = css_select("#inbox-item-#{@create.id} input[name=shown]").first["value"]
    post admin_inbox_decide_company_path(@new_co.id, "yes"), params: { shown: }
    assert @new_co.reload.verified?, flash[:alert].to_s
    assert site.reload.status_merged?, "decided with its Create"
    assert_equal "https://bluefield.example", @new_co.website
  end

  test "a No on a new company keeps it in Leads" do
    post admin_inbox_decide_path(@create.id, "no"), params: { ids: [ @create.id ] }
    assert @create.reload.status_rejected?
    lead = Lead.find_by!(kind: "company", normalized_name: "bluefield fission")
    assert lead.status_new?
    assert_equal "Said no in Today", lead.sources.sole["label"]
    assert_equal "Said no. It's kept in Leads.", flash[:notice]
  end

  test "Data Quality's own approve counts for Yes to all even where the checker doubted; the row shows both" do
    plant = new_plant("Doubted Plant")
    plant.update!(status: "needs_review", ai_recommendation: "needs_review", ai_reason: "Not sure it is nuclear")
    other = new_plant("Second Doubted Plant")
    DataQuality::Recommendations.record("#{plant.id} approve: Its NRC license names it\n#{other.id} approve: Named on the NRC page", by: "human:dq")
    get admin_inbox_path
    assert_select ".nd-panel", /Data Quality checked 2 of these 2\./
    assert_select "#inbox-item-#{plant.id}", /The checker wasn't sure: Not sure it is nuclear/
    assert_select "#inbox-item-#{plant.id}", /Data Quality checked it: Its NRC license names it/
    shown = css_select("form[action='#{admin_inbox_yes_all_path}'] input[name=shown]").first["value"]
    post admin_inbox_yes_all_path, params: { shown: }
    assert plant.reload.status_merged?, flash[:alert].to_s
  end

  test "a claim the checker contradicted with a different value never counts for Yes to all, whatever Data Quality says" do
    @create.update!(status: "needs_review", ai_recommendation: "needs_review",
      ai_reason: "#{DataQuality::Verifiers::Agent::CONTRADICTS} (the source gives Dallas): it says Dallas")
    DataQuality::Recommendations.record("#{@create.id} approve: I read it as Austin", by: "human:dq")
    get admin_inbox_path
    assert_select ".nd-panel", 0, "nothing for the button: the only approve is contradicted"
    item = DataQuality::Review.items([ @create.id ]).sole
    result = DataQuality::Recommendations.accept([ DataQuality::Recommendations::Item.new(candidate_id: @create.id, call: "approve", reason: "I read it as Austin",
      snapshot: @create.reload.dq_payload_sha256, claim: nil, subject_type: item.subject_type, subject_id: item.subject_id, why: nil, waiting: true) ],
      by: "human:tosin", first_hand: true).sole
    assert_not result.ok?
    assert_not @new_co.reload.verified?
  end

  test "a claim with no quote never counts for Yes to all, even with Data Quality's approve" do
    @page.update!(content_text: nil)
    @create.update_columns(quote: "")
    DataQuality::Recommendations.record("#{@create.id} approve: looks right", by: "human:dq")
    entry = OwnerInbox.new.sections["new_record"].find { |e| e.item.candidate_id == @create.id }
    assert_not entry.checked
    item = DataQuality::Recommendations::Item.new(candidate_id: @create.id, call: "approve", reason: "looks right", snapshot: @create.reload.dq_payload_sha256,
      claim: nil, subject_type: "Organization", subject_id: @new_co.id, why: nil, waiting: true)
    assert_not DataQuality::Recommendations.accept([ item ], by: "human:tosin", first_hand: true).sole.ok?
    assert_not @new_co.reload.verified?
  end

  test "a pending company or plant with no open claim is in Today; Create publishes it, No rejects it" do
    src = Source.create!(url: "https://www.nrc.gov/test/seeded.html", source_kind: "web_page", crawl_status: "ok", content_sha256: "s")
    seeded = give_sourced_role(Organization.create!(name: "Seeded Pending Co", verification_status: "pending"))
    no_role = Organization.create!(name: "Roleless Pending Co", verification_status: "pending")
    Evidence.create!(subject: no_role, source: Source.create!(url: "https://example.com/roleless", source_kind: "web_page", crawl_status: "ok", content_sha256: "x"),
      quote: "Roleless Pending Co.", found_by: "human")
    Evidence.create!(subject: seeded, source: src, quote: "Seeded Pending Co builds reactors.", found_by: "human")
    plant = Facility.create!(name: "PULSTAR Reactor", verification_status: "pending")
    Evidence.create!(subject: plant, source: src, quote: "NC State's PULSTAR reactor.", found_by: "human")
    get admin_inbox_path
    assert_select "#inbox-record-organization-#{seeded.id}", /Seeded Pending Co/
    assert_select "#inbox-record-facility-#{plant.id}", /PULSTAR Reactor/
    assert_select "#inbox-record-organization-#{no_role.id}", 0, "a company without a sourced category stays Data Quality's"
    assert_select "nav a[href=?]", admin_inbox_path, text: /Today\s*#{OwnerInbox.new.size}/

    post admin_inbox_decide_record_path("Organization", seeded.id, "yes")
    assert seeded.reload.verified?, flash[:alert].to_s
    post admin_inbox_decide_record_path("Facility", plant.id, "no")
    assert_equal "rejected", plant.reload.verification_status
  end

  test "companies without a category never hide an eligible one behind the page limit" do
    src = Source.create!(url: "https://example.com/paging", source_kind: "web_page", crawl_status: "ok", content_sha256: "p")
    3.times { |i| Organization.create!(name: "Roleless #{i}", verification_status: "pending").then { |o| Evidence.create!(subject: o, source: src, quote: "q", found_by: "human") } }
    eligible = give_sourced_role(Organization.create!(name: "Eligible Late Co", verification_status: "pending"))
    Evidence.create!(subject: eligible, source: src, quote: "q", found_by: "human")
    ids = OwnerInbox.new.pending_records("organization", limit: 2).map(&:id)
    assert_includes ids, eligible.id
  end

  test "decide selected (#771): every row ticked is decided as if clicked on its own, and one that stops doesn't stop the rest" do
    plant = new_plant("Ticked Plant")
    DataQuality::Recommendations.record("#{plant.id} approve: named on the NRC page\n#{@change.id} approve: its own page", by: "human:dq")
    get admin_inbox_path
    assert_select "#inbox-item-#{plant.id} input[type=checkbox][form=inbox-selected][value=?]", "claim:#{plant.id}"
    assert_select "#inbox-item-#{@create.id} input[name='selected[]']", 0, "a company's card has no box"
    assert_select "form#inbox-selected button", /Create \/ Approve selected/

    post admin_inbox_decide_selected_path, params: { decision: "yes", selected: [ "claim:#{plant.id}", "claim:#{@change.id}", "record:Plant:1" ] }
    assert plant.reload.status_merged?, "the Create"
    assert_equal "Rockville", @decided.reload.hq_city, "the change takes the new value"
    assert_match(/\ADone 2, 1 failed: unknown row\.\z/, flash[:alert])
  end

  test "No to selected says no to each; a company's card isn't selectable" do
    plant = new_plant("Selected Plant")
    post admin_inbox_decide_selected_path, params: { decision: "no", selected: [ "claim:#{plant.id}", "claim:#{@change.id}", "claim:#{@create.id}" ] }
    assert_match(/\ADone 2, 1 failed/, flash[:alert])
    assert plant.reload.status_rejected?
    assert @change.reload.status_rejected?
    assert @create.reload.status_matched?
  end

  test "at most SELECTED_MAX rows a request; the rest wait to be selected again" do
    stub = Admin::InboxController.send(:remove_const, :SELECTED_MAX)
    Admin::InboxController.const_set(:SELECTED_MAX, 1)
    plant = new_plant("Selected Plant")
    post admin_inbox_decide_selected_path, params: { decision: "no", selected: [ "claim:#{plant.id}", "claim:#{@change.id}" ] }
    assert_equal "Done 1. 1 not done yet: select again for the rest.", flash[:notice]
    assert plant.reload.status_rejected?
    assert @change.reload.status_matched?
  ensure
    Admin::InboxController.send(:remove_const, :SELECTED_MAX)
    Admin::InboxController.const_set(:SELECTED_MAX, stub)
  end

  test "a claim Data Quality said no to has no box and is never approved in a selection" do
    @change.update_columns(dq_recommendation: "reject", dq_reason: "a branch office")
    get admin_inbox_path
    assert_select "#inbox-item-#{@change.id} input[name='selected[]']", 0
    post admin_inbox_decide_selected_path, params: { decision: "yes", selected: [ "claim:#{@change.id}" ] }
    assert_match "Data Quality says no", flash[:alert]
    assert @change.reload.status_matched?
  end

  test "a claim Data Quality hasn't checked has no box and is never approved in a selection (#777)" do
    plant = new_plant("Unjudged Plant")
    get admin_inbox_path
    assert_select "#inbox-item-#{plant.id} input[name='selected[]']", 0, "not judged yet"
    post admin_inbox_decide_selected_path, params: { decision: "yes", selected: [ "claim:#{plant.id}" ] }
    assert_match "Data Quality hasn't checked it", flash[:alert]
    assert plant.reload.status_matched?

    DataQuality::Recommendations.record("#{plant.id} approve: named on the NRC page", by: "human:dq")
    get admin_inbox_path
    assert_select "#inbox-item-#{plant.id} input[name='selected[]']", 1, "checked: it can be selected"
  end

  test "the #777 audit case: a selection of unchecked, unconfirmed and contradicted claims approves none; a selection is told apart in the history" do
    unconfirmed = claim({ "name" => "Bluefield Fission", "website" => "https://bluefield.example" }, subject: @new_co, ai_recommendation: "needs_review",
      ai_reason: "The verifier couldn't confirm this from the source")
    contradicted = claim({ "name" => "Rockville Nuclear", "hq_city" => "Annapolis" }, subject: @decided, ai_recommendation: "needs_review",
      ai_reason: "#{DataQuality::Verifiers::Agent::CONTRADICTS} (the source gives Rockville): no")
    picks = [ @create, @change, unconfirmed, contradicted ].map { |row| "claim:#{row.id}" }
    post admin_inbox_decide_selected_path, params: { decision: "yes", selected: picks }
    assert_match(/Done 0, 4 failed: a new company is decided on its card, Data Quality hasn't checked it/, flash[:alert])
    assert [ @create, @change, unconfirmed, contradicted ].none? { |row| row.reload.status_merged? }

    plant = new_plant("Audit Plant")
    DataQuality::Recommendations.record("#{plant.id} approve: named on the NRC page", by: "human:dq")
    post admin_inbox_decide_selected_path, params: { decision: "yes", selected: [ "claim:#{plant.id}" ] }
    assert_equal Admin::InboxController::SELECTED_YES, VerificationEvent.where(subject_type: "Facility", subject_id: plant.subject_id, to_status: "verified").last&.reason
  end

  test "a selection can't string an unchecked claim onto a checked row; a call changed since the page loaded is checked again under the lock (Copilot)" do
    plant = new_plant("Strung Plant")
    DataQuality::Recommendations.record("#{plant.id} approve: named on the NRC page", by: "human:dq")
    post admin_inbox_decide_selected_path, params: { decision: "yes", selected: [ "claim:#{plant.id},#{@change.id}" ] }
    assert_match "no longer in the inbox", flash[:alert]
    assert @change.reload.status_matched?, "the unchecked change rode nothing"

    DataQuality::Recommendations.record("#{@create.id} approve: named on the NRC page", by: "human:dq")
    @create.update_columns(dq_recommendation: "reject", dq_reason: "changed its mind")
    assert_equal "Data Quality says no", DataQuality::Review.approve([ @create.id ], by: "human:tosin",
      safe_check: ->(claim) { claim.reload; DataQuality::Recommendations.says_no?(claim) ? "Data Quality says no" : nil }).sole.errors.first.to_s[/Data Quality says no/]
    assert_not @new_co.reload.verified?
  end

  test "an empty selection does nothing" do
    post admin_inbox_decide_selected_path, params: { decision: "yes", selected: [ "" ] }
    assert_equal "Tick at least one row first.", flash[:alert]
    post admin_inbox_decide_selected_path, params: { decision: "yes", selected: [ "claim:#{@create.id},999999999" ] }
    assert_equal "Done 0, 1 failed: no longer in the inbox.", flash[:alert], "a row gone since the page loaded isn't counted as done"
    assert @create.reload.status_matched?
    assert @create.reload.status_matched?
  end
end
