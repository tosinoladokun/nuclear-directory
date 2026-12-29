require "test_helper"

# When a finished crawl still counts as failed: it read nothing.
class DataQuality::CrawlStageTest < ActiveSupport::TestCase
  Plugin = Struct.new(:stats) do
    def source_kind = "eia_generators"
    def crawl(_run) = stats
  end

  def status(stats) = DataQuality::Stages::Crawl.call(plugin: Plugin.new(stats)).status

  test "failed when no read worked, however the plug-in reports it" do
    [ { "index" => "error" }, { "page" => "blocked" }, { "list" => "disallowed", "error" => 0 }, { "pages" => { "error" => 2 } },
      { "index" => "skipped_recent", "snapshot" => "error" }, { "index" => "ok", "snapshot" => "needs_human" },
      { "index" => "changed", "pages" => { "needs_human" => 2, "not_due" => 3 } }, { "ticker list" => "skipped_recent", "lists error" => 3 } ].each do |stats|
      assert_equal "failed", status(stats), stats.inspect
    end
  end

  test "not failed when something was read, or there was nothing to read" do
    [ { "index" => "ok", "projects" => 3 }, { "index" => "skipped_recent" }, { "list" => "unchanged", "error" => 1 },
      { "pages" => { "changed" => 4, "blocked" => 1 } }, { "documents" => 0 }, {},
      { "lists error" => 1, "filings new" => 2 }, { "index" => "unchanged", "pages" => { "not_due" => 3 } } ].each do |stats|
      assert_equal "succeeded", status(stats), stats.inspect
    end
  end
end
