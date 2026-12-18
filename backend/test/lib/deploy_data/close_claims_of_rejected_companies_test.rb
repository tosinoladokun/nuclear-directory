require "test_helper"
require Rails.root.join("db/data/20261217120000_close_claims_of_rejected_companies")

class DeployData::CloseClaimsOfRejectedCompaniesTest < ActiveSupport::TestCase
  test "closes the open claims of companies a person rejected earlier, and a rerun finds none" do
    run = CrawlRun.create!(source_kind: "dummy", stage: "crawl", status: "succeeded", started_at: 1.day.ago)
    company = Organization.create!(name: "Lithios Test Co", verification_status: "rejected", verified_by: "human:tosin", verified_at: 3.days.ago, verification_reason: "not nuclear")
    source = Source.create!(url: "https://closed.test/old", source_kind: "news", crawl_status: "ok", content_sha256: "sha", content_text: "q")
    claim = Candidate.create!(source:, crawl_run: run, kind: "organization", payload: { "name" => "Lithios Test Co" }, quote: "q", status: "matched", subject: company)
    step = CloseClaimsOfRejectedCompanies.new(reason: "deploy abc, PR #1")
    capture_io { step.up }
    assert_equal "rejected", claim.reload.status
    assert_match "Lithios Test Co", step.output.join("\n")
    rerun = CloseClaimsOfRejectedCompanies.new(reason: "deploy abc, PR #1")
    capture_io { rerun.up }
    assert_match "No open claims", rerun.output.join("\n")
  end
end
