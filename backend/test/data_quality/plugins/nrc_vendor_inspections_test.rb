require "test_helper"

# The fixtures follow the NRC's vendor inspection pages as read on 28 Dec 2026
# (the 2023 rows' companies, places, dates and wording), typed into a plain
# table: they aren't saved copies of the pages. The last row is made up.
class DataQuality::Plugins::NrcVendorInspectionsTest < ActiveSupport::TestCase
  Plugin = DataQuality::Plugins::NrcVendorInspections
  PRATT = "Henry Pratt Company, Kimball, TN, limited scope inspection to assess compliance with selected portions of their quality " \
    "assurance (QA) and Part 21 programs, as they pertain to activities conducted at their facility related to the fabrication, testing, " \
    "design control, qualification, and commercial grade dedication for safety ASME code and non-code class II and III valves, valve parts, " \
    "and appurtenances for NRC's regulated facilities."

  setup do
    travel_to Time.utc(2026, 12, 28, 8)
    stub_request(:get, "https://www.nrc.gov/robots.txt").to_return(body: file_fixture("nrc/robots.txt").read)
    @index = stub_request(:get, Plugin::INDEX_URL).to_return(body: file_fixture("nrc/vendor_inspections/index.html").read)
    @years = [ 2022, 2023, 2024 ].to_h { |year| [ year, stub_request(:get, url(year)).to_return(body: html) ] }
  end

  def html = file_fixture("nrc/vendor_inspections/2023.html").read
  def url(year) = "#{Plugin::INDEX_URL}/#{year}"
  def plugin = Plugin.new(fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { }))
  def crawl = DataQuality::Stages::Crawl.call(plugin:)
  def stored(content = html, year: 2023) = Source.create!(url: url(year), source_kind: "nrc_vendor_inspections", crawl_status: "ok",
    content_text: content, content_sha256: Digest::SHA256.hexdigest(content))
  def names(source) = plugin.extract(source, nil).select { |c| c[:kind] == "organization" }.map { |c| c[:payload]["name"] }

  test "crawls each year's page from 2018 on, once, at one address" do
    stats = crawl.stats

    assert_equal({ "index" => "changed", "pages" => { "changed" => 3 } }, stats)
    assert_equal [ url(2024), url(2023), url(2022) ], Source.where(source_kind: "nrc_vendor_inspections").order(:id).pluck(:url)
  end

  test "older years are read again only after 30 days; the two newest every day" do
    crawl
    travel 1.day
    assert_equal 1, crawl.stats["pages"]["not_due"]
    assert_requested @years[2022], times: 1
    assert_requested @years[2023], times: 2

    travel 30.days
    crawl
    assert_requested @years[2022], times: 2
  end

  test "a block stops the crawl" do
    stub_request(:get, url(2024)).to_return(status: 403, body: file_fixture("nrc/akamai-403.html").read)

    assert_equal "2024 page blocked", crawl.stats["stopped"]
    assert_not_requested @years[2023]
  end

  test "an index with no years, or a page with no inspections, needs a person" do
    stub_request(:get, url(2024)).to_return(body: "<html><body><p>We moved things around.</p></body></html>")
    assert_equal({ "needs_human" => 1, "changed" => 2 }, crawl.stats["pages"])
    page = Source.find_by!(url: url(2024))
    assert page.crawl_needs_human?
    assert_raises(Plugin::RowsMissing) { plugin.extract(page, nil) }

    travel 1.day
    stub_request(:get, Plugin::INDEX_URL).to_return(body: "<html><body><p>Moved.</p></body></html>")
    assert_equal [ "failed", { "index" => "needs_human" } ], crawl.then { |run| [ run.status, run.stats ] }
    assert Source.find_by!(url: Plugin::INDEX_URL).crawl_needs_human?
  end

  test "a supplier gives its company and, when the row says what it makes, the components category" do
    source = stored
    candidates = plugin.extract(source, nil)

    assert_equal [
      { kind: "organization", quote: PRATT, payload: { "name" => "Henry Pratt Company" } },
      { kind: "organization_role", quote: PRATT, payload: { "organization" => { "name" => "Henry Pratt Company" }, "role" => "components" } }
    ], candidates.first(2)
    assert candidates.all? { |c| plugin.quote_in_source?(source, c[:quote]) }
    makers = candidates.select { |c| c[:kind] == "organization_role" }.map { |c| c[:payload]["organization"]["name"] }
    assert_equal [ "Henry Pratt Company", "Thermo Fisher Scientific", "Curtiss-Wright" ], makers
  end

  test "parts manufactured by others don't make a company a manufacturer" do
    page = html.sub("related to the fabrication, testing,", "for commercial grade dedication of components manufactured by others, testing,")
    page = page.sub("qualification, and commercial grade dedication for safety", "and qualification for safety")
    claims = plugin.extract(stored(page), nil).select { |c| (c[:payload]["name"] || c[:payload].dig("organization", "name")) == "Henry Pratt Company" }

    assert_equal [ "organization" ], claims.pluck(:kind)
  end

  test "a company from an older list carries its year, to check its name still holds" do
    notes = ->(year) { plugin.extract(stored(year:), nil).select { |c| c[:kind] == "organization" }.pluck(:notes).uniq }

    assert_equal [ "Inspected in 2022: check it still trades under this name" ], notes.call(2022)
    assert_equal [ nil ], notes.call(2023)
  end

  test "US companies only, by company rather than division, and only finished QA inspections" do
    assert_equal [ "Henry Pratt Company", "Thermo Fisher Scientific", "Mistras Services", "Nutherm International, Inc", "Global Nuclear Fuel, LLC",
      "Curtiss-Wright" ], names(stored)
  end

  test "Ontario, CA is left out: on this list it's Canada" do
    assert_not_includes names(stored(html.sub("Henry Pratt Company, Kimball, TN", "Aecon Industrial, Ontario, CA"))), "Aecon Industrial"
  end

  test "the quote is the row's sentence, and U.S. doesn't end it" do
    quote = plugin.extract(stored, nil).find { |c| c[:payload]["name"] == "Mistras Services" }[:quote]

    assert quote.end_with?("for U.S. NRC regulated facilities.")
    assert_not_includes quote, "Announcement Letter"
    assert_not plugin.quote_in_source?(stored(year: 2022), "Henry Pratt Company makes the best valves")
  end

  test "a company the directory has isn't proposed, even one a person turned down, unless this page proposed it" do
    company = Organization.create!(name: "Henry Pratt Company", slug: "henry-pratt", verification_status: "rejected", verified_by: "human:tosin")
    company.aliases.find_or_create_by!(alias: "Henry Pratt Company")
    source = stored
    assert_not_includes names(source), "Henry Pratt Company"

    source.candidates.create!(kind: "organization", payload: { "name" => "Henry Pratt Company" }, quote: PRATT, status: "merged",
      subject_type: "Organization", subject_id: company.id)
    assert_includes names(source), "Henry Pratt Company"
  end

  test "the whole pipeline run proposes one year a night, newest first" do
    Role.find_or_create_by!(key: "components") { |role| role.name = "Components" }
    crawl
    run = DataQuality::Stages::Extract.call(plugin:)

    assert_equal 2, run.stats["deferred"]
    assert_equal [ url(2024) ], Source.where(id: Candidate.select(:source_id)).pluck(:url)

    DataQuality::Stages::Match.call(plugin:)
    pratt = Organization.joins(:aliases).find_by!(organization_aliases: { alias: "Henry Pratt Company" })
    assert_equal "pending", pratt.verification_status
    assert_nil pratt.hq_city
    role = Candidate.where(kind: "organization_role").find { |claim| claim.payload.dig("organization", "name") == "Henry Pratt Company" }
    assert_equal [ "matched", "components" ], [ role.status, role.payload["role"] ]

    DataQuality::Stages::Extract.call(plugin:)
    assert_equal 1, Candidate.where(kind: "organization").where("payload->>'name' = 'Henry Pratt Company'").count
  end
end
