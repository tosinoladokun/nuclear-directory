require "test_helper"

# Data Quality, 11 Nov: a pending company is one Create. Its other company claims (a website or description from
# its own page) go with that row when checked, never as a Create of their own.
class OneCreatePerCompanyTest < ActiveSupport::TestCase
  setup do
    @page = Source.create!(url: "https://www.nrc.gov/test/one.html", source_kind: "dummy", crawl_status: "ok", content_sha256: "sha", content_text: "q")
    first = CrawlRun.create!(source_kind: "dummy", stage: "crawl", status: "succeeded", started_at: 2.days.ago)
    Candidate.create!(source: @page, crawl_run: first, kind: "organization", payload: { "name" => "x" }, quote: "q", status: "rejected")
    @run = CrawlRun.create!(source_kind: "dummy", stage: "crawl", status: "succeeded", started_at: 1.day.ago)
    @company = give_sourced_role(Organization.create!(name: "Leapfrog Nuclear Co", verification_status: "pending"))
    @site = Source.create!(url: "https://leapfrog.example", source_kind: "dummy", crawl_status: "ok", content_sha256: "sha", content_text: "Leapfrog builds reactors.")
  end

  def claim(source:, payload:, quote: "q", **extra)
    says_nuclear_work Candidate.create!(source:, crawl_run: @run, kind: "organization", status: "matched", quote:, payload: { "name" => "Leapfrog Nuclear Co", **payload },
      subject_type: "Organization", subject_id: @company.id, ai_source_sha256: "sha", **extra)
  end

  def creates = OwnerInbox.new.sections["new_record"].select { |entry| Candidate.find(entry.item.candidate_id).subject_id == @company.id }

  test "the company's checked website claim goes with its one Create; an unchecked one waits" do
    create = claim(source: @page, payload: {}, proposed_subject: true, ai_recommendation: "recommend_publish")
    website = claim(source: @site, payload: { "website" => "https://leapfrog.example" }, quote: "Leapfrog builds reactors.")
    DataQuality::Recommendations.record("#{website.id} approve: its own site", by: "human:dq")
    unchecked = claim(source: @site, payload: { "description" => "Builds reactors." }, quote: "Leapfrog builds reactors.")

    entry = creates.sole
    assert_equal create.id, entry.item.candidate_id
    assert_includes entry.ids, website.id
    assert_not_includes entry.ids, unchecked.id
  end

  test "an approval made before the claim was edited no longer rides along" do
    claim(source: @page, payload: {}, proposed_subject: true, ai_recommendation: "recommend_publish")
    website = claim(source: @site, payload: { "website" => "https://leapfrog.example" }, quote: "Leapfrog builds reactors.")
    DataQuality::Recommendations.record("#{website.id} approve: its own site", by: "human:dq")
    website.update!(payload: website.payload.merge("website" => "https://elsewhere.example"))
    assert_not_includes creates.sole.ids, website.id
  end

  test "after his No, what's left on the company stays with Data Quality, not as another Create" do
    create = claim(source: @page, payload: {}, proposed_subject: true, ai_recommendation: "recommend_publish")
    claim(source: @site, payload: { "description" => "Builds reactors." }, quote: "Leapfrog builds reactors.", status: "needs_review")
    DataQuality::Review.reject(creates.sole.ids, by: "human:tosin", reason: "Said no in Today")
    assert create.reload.status_rejected?
    assert_empty creates
  end

  # PSStech (416) and Studsvik (400), as they were: the claim that proposed the company has no verdict, so it never
  # shows; his No lands on another company claim; the company stayed pending and came back with the next one.
  def proposed_but_unshown = claim(source: @page, payload: { "website" => "https://leapfrog.example" }, proposed_subject: true)

  def description_claim
    claim(source: @site, payload: { "description" => "Builds reactors." }, quote: "Leapfrog builds reactors.", ai_recommendation: "recommend_publish")
  end

  def legal_name_claim
    claim(source: @site, payload: { "legal_name" => "Leapfrog Nuclear, Inc." }, quote: "Leapfrog builds reactors.", ai_recommendation: "recommend_publish")
  end

  def about_company(inbox = OwnerInbox.new)
    entries = inbox.sections.values.flatten
    claims = Candidate.where(id: entries.flat_map(&:ids)).to_a
    claims.select { |c| c.payload["name"] == "Leapfrog Nuclear Co" } + inbox.records.select { |fact| fact.type == "Organization" && fact.id == @company.id }
  end

  def say_no(reason: "Said no in Today")
    DataQuality::Review.reject(creates.sole.ids, by: "human:tosin", reason:)
  end

  test "PSStech: a No on a claim that didn't propose the company declines it, and its other claims stay out" do
    proposed_but_unshown
    first = description_claim
    travel(-1.minute) { legal_name_claim }
    assert_predicate about_company, :any?
    DataQuality::Review.reject([ first.id ], by: "human:tosin", reason: "Said no in Today")
    assert_equal "pending", @company.reload.verification_status, "its proposing claim is still open"
    assert_empty about_company
  end

  test "Studsvik: claims found after his No don't bring the company back, as a row or as a record" do
    proposed_but_unshown
    description_claim
    say_no(reason: "Said no in Today (selected)")
    legal_name_claim
    role = @company.organization_roles.first
    Candidate.create!(source: @site, crawl_run: @run, kind: "organization_role", status: "matched", quote: "Leapfrog builds reactors.",
      payload: { "name" => "Leapfrog Nuclear Co", "role" => role.role.key }, subject_type: "OrganizationRole", subject_id: role.id,
      proposed_subject: true, ai_recommendation: "recommend_publish", ai_source_sha256: "sha")
    assert_empty about_company

    # Every claim decided since: still not offered on its own record.
    Candidate.where(status: %w[matched]).update_all(status: "rejected")
    assert_empty about_company
  end

  test "a link to a declined company stays out, and another company still shows" do
    proposed_but_unshown
    description_claim
    say_no
    other = Organization.create!(name: "Published Co", verification_status: "verified", verified_by: "human:tosin", verified_at: Time.current)
    link = Relationship.create!(from_organization: @company, to_organization: other, relationship_type: "supplies")
    supplies = Candidate.create!(source: @site, crawl_run: @run, kind: "relationship", status: "matched", quote: "Leapfrog builds reactors.",
      payload: { "from" => @company.name, "to" => other.name, "type" => "supplies" }, subject_type: "Relationship", subject_id: link.id,
      proposed_subject: true, ai_recommendation: "recommend_publish", ai_source_sha256: "sha")
    deal = DealTerm.create!(link: link, term_type: "offtake", capacity_mw: 100)
    term = Candidate.create!(source: @site, crawl_run: @run, kind: "deal_term", status: "matched", quote: "Leapfrog builds reactors.",
      payload: { "term_type" => "offtake" }, subject_type: "DealTerm", subject_id: deal.id, proposed_subject: true,
      ai_recommendation: "recommend_publish", ai_source_sha256: "sha")
    news = Candidate.create!(source: @site, crawl_run: @run, kind: "news_item", status: "matched", quote: "Leapfrog builds reactors.",
      payload: { "title" => "News", "url" => "https://leapfrog.example/news" }, subject_type: "Organization", subject_id: @company.id,
      ai_recommendation: "recommend_publish", ai_source_sha256: "sha")

    named_second = Candidate.create!(source: @site, crawl_run: @run, kind: "news_item", status: "matched", quote: "Leapfrog builds reactors.",
      payload: { "title" => "Deal", "url" => "https://leapfrog.example/deal", "mentions" => [ [ "Organization", other.id ], [ "Organization", @company.id ] ] },
      subject_type: "Organization", subject_id: other.id, ai_recommendation: "recommend_publish", ai_source_sha256: "sha")
    unrelated = Candidate.create!(source: @site, crawl_run: @run, kind: "news_item", status: "matched", quote: "Leapfrog builds reactors.",
      payload: { "title" => "Other", "url" => "https://leapfrog.example/other", "mentions" => [ [ "Organization", other.id ] ] },
      subject_type: "Organization", subject_id: other.id, ai_recommendation: "recommend_publish", ai_source_sha256: "sha")

    shown = OwnerInbox.new.sections.values.flatten.flat_map(&:ids)
    assert_empty shown & [ supplies.id, term.id, news.id, named_second.id ]
    assert_includes shown, unrelated.id
  end

  test "his Undo, a reopened claim, or a No that wasn't his in Today leaves the company in" do
    proposed_but_unshown
    first = description_claim
    legal_name_claim
    state = DataQuality::Review.undo_state(first.id)
    DataQuality::Review.reject([ first.id ], by: "human:tosin", reason: "Said no in Today")
    DataQuality::Review.undo_all([ DataQuality::Review.undoable(state, by: "human:tosin") ], by: "human:tosin")
    assert_predicate about_company, :any?, "undone"

    DataQuality::Review.reject([ first.id ], by: "human:tosin", reason: "The description is wrong")
    assert_predicate about_company, :any?, "a claim rejected on its own page, not the company"
  end

  test "reopening any claim of the company brings it back, at once, before the claim is matched again" do
    proposed_but_unshown
    first = description_claim
    legal_name_claim
    DataQuality::Review.reject([ first.id ], by: "human:tosin", reason: "Said no in Today")
    assert_empty about_company
    travel 1.minute do
      DataQuality::Review.reopen([ first.id ], by: "human:tosin", reason: "look again")
      assert_nil first.reload.subject_id
      assert_predicate about_company, :any?, "reopened after the No"
    end
  end

  test "a reopened claim brings the company back though his No had rejected the claim that proposed it" do
    proposing = claim(source: @page, payload: {}, proposed_subject: true, ai_recommendation: "recommend_publish")
    description = description_claim
    legal_name_claim
    DataQuality::Review.reject([ proposing.id, description.id ], by: "human:tosin", reason: "Said no in Today")
    assert_empty about_company
    travel 1.minute do
      DataQuality::Review.reopen([ description.id ], by: "human:tosin", reason: "look again")
      assert_predicate about_company, :any?
    end
  end

  test "a claim reopened within the same second as his No counts as after it" do
    proposed_but_unshown
    first = description_claim
    other = legal_name_claim
    legal_name_claim
    second = 1.hour.ago.change(usec: 0)
    # Two claims take his No, so the other still carries it once the first is reopened.
    travel_to(second + 0.2, with_usec: true) { DataQuality::Review.reject([ first.id, other.id ], by: "human:tosin", reason: "Said no in Today") }
    travel_to(second + 0.6, with_usec: true) { DataQuality::Review.reopen([ first.id ], by: "human:tosin", reason: "look again") }

    assert_predicate about_company, :any?
  end

  test "reopening a technology, licensing, link or deal term claim of the company lifts his No" do
    proposed_but_unshown
    description_claim
    say_no
    legal_name_claim
    other = Organization.create!(name: "Published Co", verification_status: "verified", verified_by: "human:tosin", verified_at: Time.current)
    link = Relationship.create!(from_organization: other, to_organization: @company, relationship_type: "supplies")
    facts = {
      "organization_technology" => OrganizationTechnology.create!(organization: @company, technology: Technology.create!(key: "fusion", name: "Fusion")),
      "licensing_stage" => LicensingStage.create!(organization: @company, stage: "pre_application", nrc_docket: "99902104", effective_on: Date.current),
      "relationship" => link,
      "deal_term" => DealTerm.create!(link:, term_type: "offtake", capacity_mw: 100)
    }
    facts.each do |kind, fact|
      rejected = Candidate.create!(source: @site, crawl_run: @run, kind:, status: "rejected", quote: "Leapfrog builds reactors.",
        payload: {}, subject_type: fact.class.name, subject_id: fact.id, reviewed_by: "human:tosin", reviewed_at: 1.minute.ago)
      assert_empty about_company, "before reopening the #{kind} claim"
      DataQuality::Review.reopen([ rejected.id ], by: "human:tosin", reason: "look again")
      assert_predicate about_company, :any?, "after reopening the #{kind} claim"
      rejected.update_columns(reopenings: [])
    end
  end

  test "a claim Data Quality said no to never rides along, even when the verifier recommended it (DQ, 12 Nov)" do
    claim(source: @page, payload: {}, proposed_subject: true, ai_recommendation: "recommend_publish")
    website = claim(source: @site, payload: { "website" => "https://leapfrog.example" }, quote: "Leapfrog builds reactors.", ai_recommendation: "recommend_publish")
    DataQuality::Recommendations.record("#{website.id} reject: not the company's site", by: "human:dq")
    assert_not_includes creates.sole.ids, website.id
  end
end
