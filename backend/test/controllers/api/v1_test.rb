require "test_helper"
require_relative "../../test_helpers/release_test_helper"

# The public API: the newest release as JSON, never the database.
class Api::V1Test < ActionDispatch::IntegrationTest
  include ReleaseTestHelper
  Recorder = Struct.new(:events) { def capture(**event) = events << event }

  setup do
    ReleaseData.reset!
    Api::V1Controller::RATE_LIMIT_STORE.clear
    stub_release
    @client = Analytics.client
    Analytics.client = Recorder.new(@events = [])
  end

  teardown do
    Analytics.client = @client
    ReleaseData.reset!
    Api::V1Controller::RATE_LIMIT_STORE.clear
  end

  test "lists companies, filtered, a page at a time" do
    body = read("/api/v1/companies")
    assert_equal [ 3, nil, %w[centrus georgia-power triso-x] ], [ body["total"], body["next_offset"], slugs(body, "companies") ]
    assert_equal %w[buckets description hq_city hq_state name roles slug status technologies url], body["companies"].first.keys.sort
    assert_equal %w[companies credit next_offset release total], body.keys.sort
    assert_equal({ "version" => "2026.12", "released_on" => "2026-12-10" }, body["release"].slice("version", "released_on"))

    assert_equal %w[triso-x], slugs(read("/api/v1/companies?category=fuel&hq_state=tn"), "companies")
    assert_equal %w[triso-x], slugs(read("/api/v1/companies?q=X-energy+Fuel"), "companies"), "another name"
    assert_equal %w[centrus], slugs(read("/api/v1/companies?role=enrichment"), "companies")
    first = read("/api/v1/companies?limit=2")
    assert_equal [ 3, 2, 2 ], [ first["total"], first["next_offset"], first["companies"].size ]
    last = read("/api/v1/companies?limit=2&offset=2")
    assert_equal [ nil, %w[triso-x] ], [ last["next_offset"], slugs(last, "companies") ]
    assert_equal [ nil, [] ], read("/api/v1/companies?offset=50").values_at("next_offset", "companies")
  end

  test "one company with its links and every source they point to" do
    body = read("/api/v1/companies/triso-x")
    assert_equal %w[companies company credit links next_offset release sources total_links].excluding("companies"), body.keys.sort
    assert_equal [ "TRISO-X, LLC", [ 1 ] ], body["company"].values_at("legal_name", "source_ids")
    assert_equal [ "supplies", "centrus", "triso-x", [ 2 ] ], body["links"].sole.values_at("type", "from_slug", "to_slug", "source_ids")
    assert_equal [ 1, 2 ], body["sources"].map { |source| source["id"] }.sort
    assert_empty read("/api/v1/companies/triso-x?link_type=owns")["links"]
  end

  test "lists plants by whole plant, or by reactor, and gives one with its units and companies" do
    assert_equal %w[plant-vogtle lab-reactor], slugs(read("/api/v1/plants"), "plants")
    assert_equal %w[plant-vogtle], slugs(read("/api/v1/plants?state=GA&status=operating"), "plants")
    assert_equal %w[lab-reactor], slugs(read("/api/v1/plants?q=LAB"), "plants")
    assert_equal %w[vogtle-3 vogtle-4], slugs(read("/api/v1/plants?reactor_type=pwr"), "plants"), "a reactor type is stated on units"

    body = read("/api/v1/plants/plant-vogtle")
    assert_equal %w[companies credit plant release sources total_links units], body.keys.sort
    assert_equal [ "Plant Vogtle", "2234.0" ], body["plant"].values_at("name", "capacity_mw")
    assert_equal %w[vogtle-3 vogtle-4], slugs(body, "units")
    assert_equal [ [ "operates", nil ], [ "owns", "45.7" ] ], body["companies"].map { |link| link.values_at("type", "ownership_pct") }.sort_by(&:first)
  end

  test "categories are the site's, with the release's counts" do
    rows = read("/api/v1/categories")["categories"]
    assert_equal Category.buckets.map(&:key), rows.map { |row| row["key"] }
    assert_equal({ "key" => "fuel", "name" => "Fuel and materials", "companies" => 2 }, rows.find { |row| row["key"] == "fuel" })
    assert_equal ReleaseData::Tools::SearchCompanies::BUCKETS.sort, rows.map { |row| row["key"] }.sort, "each one is a category to filter by"
  end

  test "a question that can't be answered as asked is refused with what to send" do
    { "/api/v1/companies?state=TN" => /Unknown parameter state\. Use q, category/, "/api/v1/companies?category=fusion" => /must be one of/,
      "/api/v1/companies?hq_state=Tenn" => /two-letter/, "/api/v1/companies?q=" => /Give q a value/, "/api/v1/companies?q[]=a" => /Give q a value/,
      "/api/v1/companies?q=%FF" => /can't be read/, "/api/v1/companies?q=a&q[b]=c" => /can't be read/, "/api/v1/companies?limit=101" => /from 1 to 100/, "/api/v1/companies?limit=0" => /limit/, "/api/v1/companies?limit=ten" => /limit/,
      "/api/v1/companies?offset=-1" => /offset/, "/api/v1/plants?status=open" => /must be one of operating/, "/api/v1/categories?q=a" => /takes none/,
      "/api/v1/companies/centrus?limit=5" => /Unknown parameter limit/ }.each do |path, message|
      get path
      assert_response :bad_request, path
      assert_match message, response.parsed_body["error"], path
      assert_equal "*", response.headers["Access-Control-Allow-Origin"], path
    end
    { "/api/v1/companies/nobody" => /No company has the slug nobody/, "/api/v1/plants/nowhere" => /No plant has the slug/, "/api/v1/reactors" => %r{/api\.\z},
      "/api/v1" => /No such address/ }.each do |path, message|
      get path
      assert_response :not_found, path
      assert_match message, response.parsed_body["error"], path
      assert_equal "*", response.headers["Access-Control-Allow-Origin"]
    end
  end

  test "open to any site, cached for an hour, no cookie and no database" do
    get "/api/v1/companies" # loads the release
    queries = 0
    ActiveSupport::Notifications.subscribed(->(*) { queries += 1 }, "sql.active_record") { %w[companies companies/centrus plants plants/plant-vogtle categories].each { |path| read("/api/v1/#{path}") } }
    assert_equal 0, queries
    assert_equal [ "*", nil ], response.headers.to_h.values_at("access-control-allow-origin", "set-cookie")
    assert_match(/max-age=3600/, response.headers["Cache-Control"])
    get "/api/v1/categories", headers: { "If-None-Match" => response.headers["ETag"] }
    assert_response :not_modified
  end

  test "60 requests a minute from one address, then a readable 429" do
    60.times { get "/api/v1/categories" }
    assert_response :success
    get "/api/v1/categories"
    assert_response :too_many_requests
    assert_equal [ "60", "*" ], response.headers.to_h.values_at("retry-after", "access-control-allow-origin")
    assert_match(/Try again in a minute/, response.parsed_body["error"])
    get "/api/v1/categories", headers: { "REMOTE_ADDR" => "203.0.113.9" }
    assert_response :success
  end

  test "an IPv6 block of addresses (/64) counts as one visitor" do
    60.times { |n| get "/api/v1/categories", headers: { "REMOTE_ADDR" => "2001:db8:1:2::#{(n + 1).to_s(16)}" } }
    assert_response :success
    get "/api/v1/categories", headers: { "REMOTE_ADDR" => "2001:db8:1:2::ffff" }
    assert_response :too_many_requests
    get "/api/v1/categories", headers: { "REMOTE_ADDR" => "2001:db8:1:3::1" }
    assert_response :success
  end

  test "503 while the release can't be loaded, and it isn't cached" do
    ReleaseData.reset!
    stub_request(:get, ReleaseData::LATEST_URL).to_return(status: 500)
    get "/api/v1/companies"
    assert_response :service_unavailable
    assert_equal "60", response.headers["Retry-After"]
    assert_no_match(/max-age=3600/, response.headers["Cache-Control"].to_s)
  end

  test "records the address, the count and the words, never an email address or a phone number" do
    get "/api/v1/companies", params: { q: " Centrus " }, headers: { "User-Agent" => "python-requests/2.32" }
    [ "someone@example.org", "415\u2013555\u20130100", "555-0100", "#{"\uFB03" * 64} 415-555-0100" ].each do |q|
      get "/api/v1/companies", params: { q: }
      assert_response :success
      assert_nil @events.pop[:properties]["query"], q
    end
    get "/api/v1/categories", headers: { "User-Agent" => "jane@example.com script" }
    assert_nil @events.pop[:properties]["client"]
    # Puma hands headers over as binary; the test client doesn't unless told to.
    { "curl/8.5" => "curl", "caf\u00E9/1" => "caf\u00E9", "bad\xFF/1" => "bad\uFFFD", "jane@example.com x" => nil }.each do |agent, client|
      get "/api/v1/categories", headers: { "User-Agent" => agent.b }
      assert_response :success
      recorded = @events.pop[:properties]["client"]
      client.nil? ? assert_nil(recorded) : assert_equal(client, recorded)
    end
    get "/api/v1/plants/plant-vogtle"
    first, second = @events.map { |event| event[:properties] }
    assert_equal [ "api_called" ] * 2, @events.map { |event| event[:event] }
    assert_equal [ "companies", 1, "python-requests", "centrus" ], first.values_at("address", "results", "client", "query")
    assert_equal [ "plant", 1 ], second.values_at("address", "results")
  end

  test "the documentation page names every filter and value the API takes" do
    get api_docs_path
    assert_response :success
    text = css_select("main").text
    api = ReleaseData::PublicApi
    [ api::COMPANY_FILTERS, api::PLANT_FILTERS, api::LINK_FILTERS ].each do |filters|
      filters.each { |name, values| [ name, *(values if values.is_a?(Array)) ].each { |word| assert_includes text, word } }
    end
    assert_select ".nd-codebox pre", /curl "http:\/\/www\.example\.com\/api\/v1\/companies\?category=fuel&hq_state=TN"/
    assert_no_match(/\bfree\b/i, text)
    sample = JSON.parse(css_select(".nd-codebox__text--lines").sole.text)
    assert_empty sample.keys - %w[total next_offset companies release credit]
    assert_empty sample["companies"].sole.keys - ReleaseData::PublicApi::Companies::FIELDS, "the sample shows only fields the API gives"
  end

  private
    def read(path)
      get path
      assert_response :success, path
      response.parsed_body
    end

    def slugs(body, name) = body[name].map { |row| row["slug"] }
end
