require "test_helper"
require_relative "../../test_helpers/release_test_helper"

# #1058: the five questions an agent can ask a dataset release.
class ReleaseData::ToolsTest < ActiveSupport::TestCase
  include ReleaseTestHelper

  setup do
    ReleaseData.reset!
    stub_release
  end

  teardown { ReleaseData.reset! }

  def ask(name, **arguments) = ReleaseData::Tools.call(name, arguments)

  def refusal(name, **arguments) = assert_raises(ReleaseData::Tools::Refused) { ask(name, **arguments) }.message

  test "every answer names its release and carries the credit line, and touches no database" do
    queries = 0
    ActiveSupport::Notifications.subscribed(->(*) { queries += 1 }, "sql.active_record") do
      result = ask("get_summary", group_by: "state")
      assert_equal({ version: "2026.12", released_on: "2026-12-10", doi: "10.5281/zenodo.23703377", url: "https://nuclear-directory.org/data" }, result[:release])
      assert_equal "Nuclear Directory, nuclear-directory.org, CC BY 4.0", result[:credit]
    end
    assert_equal 0, queries
  end

  test "search_companies matches names, legal names and other names, narrows by every filter, and caps the list" do
    assert_equal [ "triso-x" ], ask("search_companies", query: "x-energy")[:companies].map { |c| c["slug"] }
    assert_equal [ "centrus", "triso-x" ], ask("search_companies", bucket: "fuel")[:companies].map { |c| c["slug"] }
    assert_equal [ "triso-x" ], ask("search_companies", bucket: "fuel", hq_state: "tn", role: "fabrication")[:companies].map { |c| c["slug"] }
    assert_equal [ "georgia-power" ], ask("search_companies", technology: "fission")[:companies].map { |c| c["slug"] }
    one = ask("search_companies", bucket: "fuel", limit: 1)
    assert_equal [ 2, 1 ], [ one[:total], one[:companies].size ]
    assert_equal "https://nuclear-directory.org/companies/centrus", one[:companies].first["url"]
    assert_match "at least one of", refusal("search_companies")
  end

  test "get_company gives every field, its links both ways with the other side's name, and their sources through evidence" do
    result = ask("get_company", slug: "triso-x")
    assert_equal "TRISO-X, LLC", result[:company]["legal_name"]
    link = result[:links].sole
    assert_equal [ "supplies", "Centrus", "TRISO-X", "HALEU supply." ], link.values_at("type", "from_name", "to_name", "description")
    assert_equal [ [ 1 ], [ 2 ] ], [ result[:company]["source_ids"], link["source_ids"] ]
    assert_equal [ "https://source1.example", "https://source2.example" ], result[:sources].map { |s| s["url"] }
    assert_equal 0, ask("get_company", slug: "triso-x", link_type: "owns")[:total_links]
    assert_equal "No company with slug nobody. Try search_companies.", refusal("get_company", slug: "nobody")
  end

  test "get_company pages through many links, and every source id in an answer is in its sources" do
    tables = release_tables
    ids = (1..70).to_a
    tables["companies"] += ids.map { |n| company_row("lab-#{n}", "Lab #{n}") }
    tables["relationships"] += ids.map { |n| link_row("company-#{n + 100}", "funds", "centrus", "companies", "lab-#{n}") }
    tables["sources"] = (1..300).map { |id| tables["sources"].first.merge("id" => id, "url" => "https://source#{id}.example") }
    tables["evidence"] += ids.flat_map { |n| (0..2).map { |k| { "fact_table" => "relationships", "fact_key" => "company-#{n + 100}", "fact_part" => nil, "source_id" => n * 4 + k } } }
    ReleaseData.reset!
    stub_release(tables:)

    seen, offset = [], 0
    while offset
      page = ask("get_company", slug: "centrus", link_type: "funds", offset:)
      assert_operator page[:links].size, :<=, 20
      cited = page[:links].flat_map { |link| link["source_ids"] } + page[:company]["source_ids"]
      assert_empty cited - page[:sources].map { |source| source["id"] }
      seen += page[:links].map { |link| link["to_slug"] }
      offset = page[:next_offset]
    end
    assert_equal ids.map { |n| "lab-#{n}" }, seen

    tables["evidence"] += (1..50).map { |id| { "fact_table" => "companies", "fact_key" => "centrus", "fact_part" => nil, "source_id" => id } }
    ReleaseData.reset!
    stub_release(tables:)
    record = ask("get_company", slug: "centrus", link_type: "supplies")[:company]
    assert_equal [ 20, 50 ], [ record["source_ids"].size, record["total_sources"] ]
  end

  test "list_facilities lists sites by default, units for a reactor type, and filters" do
    assert_equal [ "plant-vogtle", "lab-reactor" ], ask("list_facilities")[:facilities].map { |f| f["slug"] }
    pwr = ask("list_facilities", reactor_type: "pwr", state: "ga", status: "operating")
    assert_equal [ "unit", 2 ], [ pwr[:level], pwr[:total] ]
    assert_equal [ "1117.0", "1117.0" ], pwr[:facilities].map { |f| f["capacity_mw"] }
    assert_equal [ "lab-reactor" ], ask("list_facilities", facility_type: "research_reactor", limit: 500)[:facilities].map { |f| f["slug"] }
  end

  test "get_facility gives a site's units, the companies linked to it and to its units, and their sources" do
    result = ask("get_facility", slug: "plant-vogtle")
    assert_equal %w[vogtle-3 vogtle-4], result[:units].map { |u| u["slug"] }
    assert_equal [ [ "owns", "Georgia Power", "plant-vogtle", "45.7" ], [ "operates", "Georgia Power", "vogtle-3", nil ] ],
      result[:companies].map { |c| c.values_at("type", "name", "facility_slug", "ownership_pct") }
    assert_equal [ [ 3 ], [] ], result[:units].map { |u| u["source_ids"] }
    assert_equal [ [ 4 ], [] ], result[:companies].map { |c| c["source_ids"] }
    assert_equal [ 3, 4 ], result[:sources].map { |s| s["id"] }.sort
    assert_match "No facility with slug vogtle-9", refusal("get_facility", slug: "vogtle-9")
  end

  test "get_summary counts sites, reactors or companies, and sums operating capacity once" do
    assert_equal [ { key: "GA", sites: 1, operating_capacity_mw: 2234.0 }, { key: "ID", sites: 1 } ], ask("get_summary", group_by: "state")[:groups]
    assert_equal({ key: "PWR", reactors: 2, operating_capacity_mw: 2234.0 }, ask("get_summary", group_by: "reactor_type")[:groups].first)
    assert_includes ask("get_summary", group_by: "status")[:groups], { key: "not stated", sites: 1 }
    assert_equal [ { key: "fuel", companies: 2 }, { key: "utilities", companies: 1 } ], ask("get_summary", group_by: "bucket")[:groups]
  end

  test "the release is read once, checked again after an hour, and a new one replaces it" do
    ask("get_summary", group_by: "state")
    ask("get_summary", group_by: "bucket")
    assert_requested :get, ReleaseData::LATEST_URL, times: 1

    newer = release_tables.merge("companies" => release_tables["companies"].first(1))
    stub_release(version: "2027.01", tables: newer)
    travel 30.minutes
    assert_equal "2026.12", ask("get_summary", group_by: "bucket")[:release][:version]
    travel 31.minutes
    assert_equal "2027.01", ask("get_summary", group_by: "bucket")[:release][:version]
  end

  test "while one call loads, the others don't wait for it" do
    lock = ReleaseData.instance_variable_get(:@lock)
    loading = Queue.new
    done = Queue.new
    holder = Thread.new { lock.synchronize { loading << true; done.pop } }
    loading.pop
    assert_raises(ReleaseData::Unavailable) { ask("get_summary", group_by: "state") }
    done << true
    holder.join
    assert ask("get_summary", group_by: "state")
  end

  test "a release that can't be read, is cut off or points elsewhere never replaces the one in memory" do
    ask("get_summary", group_by: "state")
    stub_release(version: "2027.01", counts: release_tables.transform_values(&:size).merge("evidence" => 99))
    travel 61.minutes
    assert_equal "2026.12", ask("get_summary", group_by: "state")[:release][:version]

    stub_request(:get, ReleaseData::LATEST_URL).to_return(status: 500)
    travel 61.minutes
    assert_equal "2026.12", ask("get_summary", group_by: "state")[:release][:version]

    ReleaseData.reset!
    assert_raises(ReleaseData::Unavailable) { ask("get_summary", group_by: "state") }
    stub_release
    assert_raises(ReleaseData::Unavailable, "not tried again within a minute") { ask("get_summary", group_by: "state") }
    travel 2.minutes
    assert ask("get_summary", group_by: "state")

    ReleaseData.reset!
    stub_request(:get, ReleaseData::LATEST_URL).to_return(body: JSON.generate("version" => "2027.01", "released_on" => "2027-01-01",
      "counts" => { "companies" => 0 }, "files" => { "companies" => { "json" => "https://example.com/companies.json" } }))
    assert_raises(ReleaseData::Unavailable) { ask("get_summary", group_by: "state") }
    assert_not_requested :get, "https://example.com/companies.json"
  end
end
