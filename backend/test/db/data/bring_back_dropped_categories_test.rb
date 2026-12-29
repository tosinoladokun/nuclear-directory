require "test_helper"
load Rails.root.join("db/data/20261229190000_bring_back_dropped_categories.rb")

# Three categories Data Quality approved, left out by the new company card's default: pending again, for Tosin to decide.
class BringBackDroppedCategoriesTest < ActionDispatch::IntegrationTest
  BY = "human:tosin"

  setup do
    # The source kind has been read before, so its claims aren't a first batch.
    old = CrawlRun.create!(source_kind: "company_pages", stage: "crawl", status: "succeeded", started_at: 3.days.ago)
    Candidate.create!(source: page("https://old.test"), crawl_run: old, kind: "organization", payload: { "name" => "x" }, quote: "q", status: "rejected")
    @run = CrawlRun.create!(source_kind: "company_pages", stage: "crawl", status: "succeeded", started_at: 1.day.ago)
    role = Role.find_or_create_by!(key: "reactor_services") { |row| row.name = "Reactor services" }
    @claims = BringBackDroppedCategories::CLAIMS.map do |id, (company_id, name)|
      company = Organization.create!(id: company_id, name:, verification_status: "verified", verified_by: BY)
      left_out(id, OrganizationRole.create!(organization: company, role:, verification_status: "pending"), name)
    end
  end

  def page(url) = Source.create!(url:, source_kind: "company_pages", crawl_status: "ok", content_sha256: "sha", content_text: "We inspect reactors.")

  def left_out(id, role, name)
    claim = Candidate.create!(id:, source: page("https://co#{id}.test"), crawl_run: @run, kind: "organization_role", quote: "We inspect reactors.",
      payload: { "organization" => { "name" => name }, "role" => "reactor_services" }, status: "matched", subject: role, proposed_subject: true,
      ai_recommendation: "needs_review", ai_reason: "#{DataQuality::Verifiers::Agent::CONTRADICTS}: only tests metals", ai_checked_at: 2.hours.ago, ai_source_sha256: "sha")
    claim.update_columns(dq_recommendation: "approve", dq_reason: "It inspects reactors", dq_by: "agent:data-quality", dq_at: 1.hour.ago,
      dq_payload_sha256: DataQuality::Recommendations.digest(claim.reload))
    assert DataQuality::Review.reject([ id ], by: BY, reason: CompanyCard::LEFT_OUT).all?(&:ok?)
    assert role.reload.rejected?
    claim.reload
  end

  def run_it = BringBackDroppedCategories.new(reason: "deploy abc1234, PR #1").tap(&:up)

  test "each role is pending again and its claim open with Data Quality's yes; Today lists it, and a yes publishes it" do
    run_it
    @claims.each(&:reload)
    assert_equal [ "needs_review" ], @claims.map(&:status).uniq, "never the checker's to read again"
    assert_equal [ "pending" ], @claims.map { |claim| claim.subject.verification_status }.uniq
    assert_equal [ [ "approve", "It inspects reactors" ] ], @claims.map { |claim| [ claim.dq_recommendation, claim.dq_reason ] }.uniq
    assert(@claims.all? { |claim| DataQuality::Recommendations.current?(claim) }, "still Data Quality's yes")
    assert_equal CompanyCard::LEFT_OUT, @claims.first.reopenings.last["rejection"]
    assert_match "deploy abc1234, PR #1", @claims.first.subject.verification_events.order(:id).last.reason
    assert_equal @claims.map(&:id).sort, OwnerInbox.new.groups.values.flatten.map(&:id).sort & @claims.map(&:id)

    sign_in_as users(:admin)
    get admin_inbox_path
    assert_response :success
    @claims.each { |claim| assert_select "#inbox-item-#{claim.id}", 1 }

    assert DataQuality::Review.approve([ @claims.first.id ], by: BY).all?(&:ok?)
    assert @claims.first.subject.reload.verified?
  end

  test "a rerun, or one decided since, changes nothing" do
    @claims.first.update_columns(status: "merged")
    run_it
    assert @claims.first.subject.reload.rejected?, "not touched"
    assert @claims.last.subject.reload.pending?
    assert_no_difference("VerificationEvent.count") { assert(run_it.output.none? { |line| line.start_with?("Reopened claim") }) }
  end

  test "a company turned down or taken off since keeps its category closed" do
    @claims.first.subject.organization.unpublish!(by: BY, reason: "Not nuclear")
    run_it
    assert_equal %w[rejected needs_review needs_review], @claims.map { |claim| claim.reload.status }
    assert @claims.first.subject.reload.rejected?
  end

  test "another one left out over Data Quality's yes is named, not changed" do
    company = Organization.create!(name: "Fourth Co", verification_status: "verified", verified_by: BY)
    other = left_out(99_001, OrganizationRole.create!(organization: company, role: Role.find_by!(key: "reactor_services"), verification_status: "pending"), "Fourth Co")
    assert(run_it.output.any? { |line| line.include?("claim 99001, Fourth Co") })
    assert_equal "rejected", other.reload.status
  end
end
