require "test_helper"

# What a crawl got from EIA's index page stays on its run when the crawl fails
# further on, so Sources can say the page was read (#310).
class DataQuality::EiaIndexOutcomeTest < ActiveSupport::TestCase
  { "eia_generators" => DataQuality::Plugins::EiaGenerators, "eia_plants" => DataQuality::Plugins::EiaPlants,
    "eia_owners" => DataQuality::Plugins::EiaOwners }.each do |kind, plugin|
    test "#{kind}: read, then no file link; a retry the same day isn't the index's last run" do
      helper, index_url = kind == "eia_generators" ? [ "eia_860m_index", plugin::INDEX_URL ] : [ "eia_860_index", DataQuality::Plugins::EiaPlants::INDEX_URL ]
      stub_request(:get, "https://www.eia.gov/robots.txt").to_return(body: "User-agent: *\nDisallow: /private/\n")
      stub_request(:get, index_url).to_return(body: "<p>No files today.</p>")
      crawl = -> { DataQuality::Stages::Crawl.call(plugin: plugin.new(fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { }))) }

      2.times { assert_raises(RuntimeError) { crawl.call } }

      first, retried = CrawlRun.where(source_kind: kind, stage: "crawl").order(:id).to_a
      assert_equal [ %w[failed changed], %w[failed skipped_recent] ], [ first, retried ].map { |run| [ run.status, run.stats["index"] ] }
      assert_match "link found", first.error
      assert_equal [ first ], SourceCatalog.helper_runs(helper).to_a
      assert_equal first, SourceCatalog.helpers_last_run[helper]
    end
  end
end
