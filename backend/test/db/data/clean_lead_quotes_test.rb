require "test_helper"
load Rails.root.join("db/data/20270101180000_clean_lead_quotes.rb")

class CleanLeadQuotesTest < ActiveSupport::TestCase
  Step = CleanLeadQuotes

  setup do
    @claims = Step::CLAIMS.map do |row|
      company = Organization.create!(id: row[:company], name: "Company #{row[:company]}")
      page = Source.create!(id: row[:source], url: "https://#{row[:company]}.example/#lead-finder", source_kind: "lead_finder", crawl_status: "ok",
        content_text: "<html><body><h3>News<style>.b { fill: none; }</style></h3><p>#{ERB::Util.html_escape(row[:quote])}</p></body></html>")
      Candidate.create!(id: row[:id], source: page, kind: "organization", status: "needs_review", payload: { "name" => company.name }, quote: row[:was],
        subject_type: "Organization", subject_id: company.id, ai_recommendation: "needs_review", ai_reason: "The cited quote isn't in the source")
    end
  end

  def run_it = Step.new(reason: "deploy abc1234, PR #1").tap(&:up).output

  test "each claim takes its clean quote and goes back to the checker, still waiting; a rerun changes nothing" do
    assert_equal "Cleaned 2 of 2 quotes", run_it.last
    @claims.zip(Step::CLAIMS) do |claim, row|
      assert_equal [ row[:quote], "matched", nil ], [ claim.reload.quote, claim.status, claim.ai_recommendation ]
      refute_includes claim.quote, "{"
      assert_equal "pending", Organization.find(row[:company]).verification_status
    end
    assert_equal "Cleaned 0 of 2 quotes", run_it.last
  end

  test "a claim decided since, or whose page doesn't have the clean quote, is left as it is and named" do
    decided, unquoted = @claims
    decided.update_columns(status: "merged")
    unquoted.source.update_columns(content_text: "<p>Something else</p>", content_sha256: "changed")
    output = run_it
    assert_equal Step::CLAIMS.pluck(:was), @claims.map { |claim| claim.reload.quote }
    assert_includes output, "Skipped claim #{decided.id}: it is merged, no longer waiting"
    assert_includes output, "Skipped claim #{unquoted.id}: its stored page doesn't have the clean quote"
  end
end
