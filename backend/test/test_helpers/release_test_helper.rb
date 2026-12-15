# A small dataset release, served over stubbed HTTP, for the MCP tools (#1058).
module ReleaseTestHelper
  SITE = "https://nuclear-directory.org".freeze

  def company_row(slug, name, **fields)
    { "slug" => slug, "name" => name, "legal_name" => nil, "aliases" => [], "website" => "https://#{slug}.example", "description" => "#{name} description.",
      "hq_city" => nil, "hq_state" => nil, "country_code" => "US", "founded_year" => nil, "status" => "active", "buckets" => [], "roles" => [],
      "technologies" => [], "checked_on" => "2026-12-01", "url" => "#{SITE}/companies/#{slug}" }.merge(fields.stringify_keys)
  end

  def facility_row(slug, name, **fields)
    { "slug" => slug, "name" => name, "level" => "site", "site_slug" => nil, "facility_type" => "power_reactor", "status" => "operating",
      "technology" => nil, "reactor_type" => nil, "capacity_mw" => nil, "nrc_docket" => nil, "eia_plant_id" => nil, "city" => nil, "state" => "GA",
      "country_code" => "US", "latitude" => nil, "longitude" => nil, "checked_on" => "2026-12-01", "url" => "#{SITE}/plants/#{slug}" }.merge(fields.stringify_keys)
  end

  def link_row(id, type, from, to_table, to, **fields)
    { "id" => id, "type" => type, "from_slug" => from, "to_table" => to_table, "to_slug" => to, "ownership_pct" => nil, "description" => nil,
      "started_on" => nil, "ended_on" => nil, "checked_on" => "2026-12-01" }.merge(fields.stringify_keys)
  end

  def release_tables
    {
      "companies" => [
        company_row("georgia-power", "Georgia Power", hq_city: "Atlanta", hq_state: "GA", buckets: %w[utilities], roles: %w[utility operator], technologies: %w[fission]),
        company_row("triso-x", "TRISO-X", legal_name: "TRISO-X, LLC", aliases: [ "X-energy fuel" ], hq_city: "Oak Ridge", hq_state: "TN", buckets: %w[fuel], roles: %w[fabrication]),
        company_row("centrus", "Centrus", hq_city: "Bethesda", hq_state: "MD", buckets: %w[fuel], roles: %w[enrichment])
      ],
      "facilities" => [
        facility_row("plant-vogtle", "Plant Vogtle", capacity_mw: "2234.0", eia_plant_id: "649"),
        facility_row("vogtle-3", "Vogtle 3", level: "unit", site_slug: "plant-vogtle", reactor_type: "PWR", capacity_mw: "1117.0"),
        facility_row("vogtle-4", "Vogtle 4", level: "unit", site_slug: "plant-vogtle", reactor_type: "PWR", capacity_mw: "1117.0"),
        facility_row("lab-reactor", "Lab Reactor", facility_type: "research_reactor", status: nil, state: "ID")
      ],
      "relationships" => [
        link_row("facility-1", "operates", "georgia-power", "facilities", "vogtle-3"),
        link_row("facility-2", "owns", "georgia-power", "facilities", "plant-vogtle", ownership_pct: "45.7"),
        link_row("company-1", "supplies", "centrus", "companies", "triso-x", description: "HALEU supply.")
      ],
      "sources" => (1..4).map do |id|
        { "id" => id, "url" => "https://source#{id}.example", "title" => "Source #{id}", "publisher" => "Publisher", "document_type" => "company_page",
          "published_on" => nil, "accessed_on" => "2026-12-01" }
      end,
      "evidence" => [
        [ "companies", "triso-x", 1 ], [ "relationships", "company-1", 2 ], [ "facilities", "vogtle-3", 3 ], [ "relationships", "facility-2", 4 ]
      ].map { |table, key, source| { "fact_table" => table, "fact_key" => key, "fact_part" => nil, "source_id" => source } }
    }
  end

  def stub_release(version: "2026.12", tables: release_tables, counts: nil)
    urls = tables.keys.index_with { |table| "#{ReleaseData::REPOSITORY}v#{version}/#{table}.json" }
    tables.each { |table, rows| stub_request(:get, urls[table]).to_return(body: JSON.generate(rows)) }
    latest = { "version" => version, "released_on" => "2026-12-10", "doi" => nil, "concept_doi" => nil,
      "counts" => counts || tables.transform_values(&:size), "files" => urls.transform_values { |url| { "json" => url } } }
    stub_request(:get, ReleaseData::LATEST_URL).to_return(body: JSON.generate(latest))
  end
end
