require "test_helper"

# A company a person rejected takes its open attached claims with it (#1074).
class DataQuality::ClosedCompanyTest < ActiveSupport::TestCase
  setup do
    @run = CrawlRun.create!(source_kind: "dummy", stage: "crawl", status: "succeeded", started_at: 1.day.ago)
    @company = Organization.create!(name: "Turner Test Co", verification_status: "pending")
    @other = Organization.create!(name: "Partner Test Co", verification_status: "verified", verified_by: "human:tosin", verified_at: Time.current)
    @role = OrganizationRole.create!(organization: @company, role: Role.create!(key: "closed_company_role", name: "Builder"), verification_status: "pending")
    @link = Relationship.create!(from_organization: @other, to_organization: @company, relationship_type: "supplies", verification_status: "pending")
  end

  def claim(subject, kind: "organization", **options)
    source = Source.create!(url: "https://closed.test/#{SecureRandom.hex(4)}", source_kind: "news", crawl_status: "ok", content_sha256: "sha", content_text: "q")
    Candidate.create!(source:, crawl_run: @run, kind:, payload: { "name" => "Turner Test Co" }, quote: "q", status: "matched", subject:, **options)
  end

  def reject!(company, by: "human:tosin") = company.reject!(by:, reason: "not nuclear")

  test "rejecting a company closes the open claims on it, its roles and its links, with a note" do
    own, on_role, on_link = claim(@company), claim(@role, kind: "organization_role"), claim(@link, kind: "relationship")
    reject!(@company)
    [ own, on_role, on_link ].each do |c|
      assert_equal "rejected", c.reload.status
      assert_equal "human:tosin", c.reviewed_by
      assert_match "Closed with its company: Turner Test Co was rejected by human:tosin", c.notes
    end
  end

  test "a claim a person already decided, and another company's own claims, are left alone" do
    merged = claim(@company, status: "merged")
    elsewhere = claim(@other)
    unattached = claim(nil, status: "new")
    reject!(@company)
    assert_equal %w[merged matched new], [ merged, elsewhere, unattached ].map { |c| c.reload.status }
  end

  test "news naming several companies is left for Today" do
    story = claim(@company, kind: "news_item")
    reject!(@company)
    assert_equal "matched", story.reload.status
  end

  test "a person rejecting what an agent rejected closes the claims too" do
    open = claim(@company)
    reject!(@company, by: "agent:verifier/test")
    assert_equal "matched", open.reload.status
    reject!(Organization.find(@company.id))
    assert_equal "rejected", open.reload.status
  end

  test "rejecting through Review.reject_fact closes the claims" do
    open = claim(@company)
    result = DataQuality::Review.reject_fact(type: "Organization", id: @company.id, by: "human:tosin", reason: "not nuclear")
    assert result.ok?, result.errors.to_sentence
    assert_equal "rejected", open.reload.status
  end

  test "a company verified again while the claims were being locked keeps them" do
    open = claim(@company)
    reject!(@company)
    open.update_columns(status: "matched")
    stale = Organization.find(@company.id)
    @company.update_columns(verification_status: "verified")
    assert_equal 0, DataQuality::ClosedCompany.close(stale)
    assert_equal "matched", open.reload.status
  end

  test "a claim that was a lead's closes the lead with it" do
    open = claim(@company)
    lead = Lead.create!(candidate: open, status: "added", name: "Turner Test Co", normalized_name: "turner test co", kind: "company",
      sources: [], first_seen_on: Date.current, last_seen_on: Date.current)
    reject!(@company)
    assert_equal "rejected", open.reload.status
    assert_equal "ignored", lead.reload.status
  end

  test "the closing note never reads as a No on a company, which declines it in Today" do
    claim(@company)
    reject!(@company)
    refute Candidate.where(status: "rejected").where("notes LIKE ?", "#{OwnerInbox::SAID_NO}%").exists?
  end

  test "a company an agent rejected keeps its claims for a person" do
    open = claim(@company)
    reject!(@company, by: "agent:verifier/test")
    assert_equal "matched", open.reload.status
  end

  test "claims already open on a rejected company leave Today and a rerun changes nothing" do
    open = claim(@company)
    @company.update_columns(verification_status: "rejected", verified_by: "human:tosin", verified_at: Time.current)
    assert_equal 1, DataQuality::ClosedCompany.close(@company)
    assert_equal 0, DataQuality::ClosedCompany.close(@company)
    assert_equal "rejected", open.reload.status
  end
end
