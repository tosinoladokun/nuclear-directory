require "test_helper"
require Rails.root.join("db/data/20261221120000_reject_ruled_out_companies")

class DeployData::RejectRuledOutCompaniesTest < ActiveSupport::TestCase
  setup do
    @run = CrawlRun.create!(source_kind: "dummy", stage: "crawl", status: "succeeded", started_at: 1.day.ago)
    @source = Source.create!(url: "https://ruled.test/list", source_kind: "news", crawl_status: "ok", content_sha256: "sha", content_text: "q")
  end

  def company(id, name, **attributes) = Organization.create!(id:, name:, verification_status: "pending", **attributes)

  def claim(company) = Candidate.create!(source: @source, crawl_run: @run, kind: "organization", payload: { "name" => company.name }, quote: "q", status: "matched", subject: company)

  def run_step
    step = RejectRuledOutCompanies.new(reason: "deploy abc, PR #1")
    capture_io { step.up }
    step.output.join("\n")
  end

  test "rejects a ruled-out company and closes its claim, and a rerun changes nothing" do
    junk = company(420, "Ltr to Virginia State Corporation Commission")
    out = company(331, "GaNify")
    claims = [ claim(junk), claim(out) ]

    log = run_step
    assert_equal %w[rejected rejected], [ junk, out ].map { |each| each.reload.verification_status }
    assert_equal "human:tosin", junk.verified_by
    assert_match "NRC document title, not a company (deploy abc, PR #1)", junk.verification_events.last.reason
    assert_match "out of scope, owner's decision", out.verification_events.last.reason
    assert_equal %w[rejected rejected], claims.map { |each| each.reload.status }
    assert_match "closed 1 open claim", log
    assert_match "Rejected 2 of 13 companies", log

    events = VerificationEvent.count
    assert_match "Rejected 0 of 13 companies", run_step
    assert_equal events, VerificationEvent.count
  end

  test "leaves a company with another name under a listed id, one already decided, and ones not listed" do
    renamed = company(298, "Fuceltech Fusion")
    decided = Organization.create!(id: 354, name: "Jaguar Uranium Corp.", verification_status: "verified", verified_by: "human:tosin", verified_at: 1.day.ago)
    real = company(290, "AEP Nuclear Company")
    kept = claim(renamed)

    log = run_step
    assert_equal %w[pending verified pending], [ renamed, decided, real ].map { |each| each.reload.verification_status }
    assert_equal "matched", kept.reload.status
    assert_match "it is now named Fuceltech Fusion", log
    assert_match "it is already verified", log
  end

  test "locks the pages and claims of the whole batch before any company" do
    claim(company(420, "Ltr to Virginia State Corporation Commission"))
    claim(company(331, "GaNify"))
    locked = []
    record = ->(*, payload) { locked << payload[:sql][/FROM "(\w+)"/, 1] if payload[:sql].include?("FOR UPDATE") }

    ActiveSupport::Notifications.subscribed(record, "sql.active_record") { run_step }
    assert_equal %w[sources candidates organizations], locked.first(3)
  end
end
