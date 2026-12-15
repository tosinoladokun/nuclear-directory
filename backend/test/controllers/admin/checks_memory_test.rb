require "test_helper"
require_relative "../../data_quality/support/dummy_plugin"

# 1 Dec (Infra): Checks and Data Quality's list loaded every open claim's page with its stored text; on prod's data each
# added about 25 MB a load. Their pages are read without it, and only the text a check needs.
class Admin::ChecksMemoryTest < ActionDispatch::IntegrationTest
  class Recommend
    def call(candidate) = DataQuality::Verdict.new(outcome: :publish, confidence: 0.92, reason: "The row names #{candidate.payload['name']}.")
  end

  setup do
    sign_in_as users(:admin)
    run = CrawlRun.create!(source_kind: "dummy", stage: "crawl", status: "succeeded", started_at: 1.hour.ago)
    # Each claim on its own page, so the list's pages are read together (one query for several).
    @claims = %w[Alpha Beta Gamma].map do |name|
      page = Source.create!(url: "https://www.nrc.gov/test/memory-#{name.downcase}.html", source_kind: "dummy", crawl_status: "ok",
        title: "NRC test page", content_text: "#{name} Fission Co builds reactors.")
      Directory::FactWriter.write(:organization, { name: "#{name} Fission Co" })
      Candidate.create!(source: page, kind: "organization", payload: { "name" => "#{name} Fission Co" }, quote: "#{name} Fission Co builds reactors.", crawl_run: run)
    end
    DataQuality::Pipeline.run("dummy", plugin: DummyPlugin.new, only: "match")
    DataQuality::Pipeline.run("dummy", plugin: DummyPlugin.new, only: "verify", verifier: Recommend.new)
    DataQuality::Recommendations.record(@claims.map { |c| "#{c.id} approve: the page names it" }.join("\n"), by: "human:dq")
  end

  def sql_for(path)
    sql = []
    ActiveSupport::Notifications.subscribed(->(*, payload) { sql << payload[:sql] }, "sql.active_record") { get path }
    assert_response :success
    sql
  end

  test "Checks and Data Quality's list never read their pages' text together, and read page text once at most" do
    [ admin_checks_path, admin_recommendations_path ].each do |path|
      sql = sql_for(path)
      # The list's pages, read together, never with their text. (One page read on its own still is: a restatement
      # locked to confirm it, or a safe class's latest list.)
      full = sql.grep(/SELECT "sources"\.\* FROM "sources" WHERE "sources"\."id" IN/)
      assert_empty full, "#{path} read the list's pages with their text: #{full.first}"
      assert_operator sql.grep(/FROM "sources"/).grep(/"content_text" FROM/).size, :<=, 1, "#{path} read page text one page at a time"
    end
  end
end
