require "test_helper"

# The fixture is the first 6 of ARPA-E's real Nuclear Fission projects from
# its project index (fetched 2026-10-26 with the plug-in's user agent),
# trimmed to the fields the plug-in reads.
class DataQuality::Plugins::ArpaEProjectsTest < ActiveSupport::TestCase
  Plugin = DataQuality::Plugins::ArpaEProjects
  SHINE = "https://arpa-e.energy.gov/programs-and-initiatives/search-all-projects/reduce-recover-elements-destroy-undesirables-create-energy".freeze

  setup do
    stub_request(:get, "https://arpa-e.energy.gov/robots.txt").to_return(body: "User-agent: *\nDisallow: /admin/\n")
    @fission = stub_request(:get, %r{technology_sub%5D=74}).to_return(body: file_fixture("arpa_e/fission.json").read)
    @fusion = stub_request(:get, %r{technology_sub%5D=81}).to_return(body: { data: [] }.to_json)
  end

  def plugin = Plugin.new(fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { }))
  def crawl = DataQuality::Stages::Crawl.call(plugin:)
  def projects = Source.where(source_kind: "arpa_e_projects")

  test "is the plug-in for arpa_e_projects, nightly, capped" do
    assert_instance_of Plugin, DataQuality::Plugin.for("arpa_e_projects")
    assert_includes DataQuality::DailyCrawlJob::SOURCE_KINDS, "arpa_e_projects"
    assert_equal 10, plugin.new_sources_per_run
  end

  test "reads the fission and fusion projects once a day, each stored at its page, only when new or changed" do
    first = crawl
    second = crawl

    assert_equal({ "index" => "ok", "projects" => 6, "new" => 6 }, first.stats)
    assert_equal "skipped_recent", second.stats["index"]
    assert_requested @fission, times: 1
    assert_equal 6, projects.count
    line = projects.find_by!(url: SHINE).content_text
    assert_match "Organization: SHINE Technologies, LLC", line
    assert_match "Award: $4,030,306", line
    assert_match "Program: NEWTON", line
  end

  test "a block stops the crawl" do
    stub_request(:get, %r{\A#{Regexp.escape(Plugin::API_URL)}}).to_return(status: 403, body: "Forbidden")

    assert_equal "ARPA-E blocked us", crawl.stats["stopped"]
    assert_empty projects
  end

  test "an index that doesn't answer fails the run, with the connection's own error (23 nights from 6 Dec said succeeded)" do
    stub_request(:get, "https://arpa-e.energy.gov/robots.txt").to_raise(OpenSSL::SSL::SSLError.new("certificate verify failed (unable to get local issuer certificate)"))
    run = crawl

    assert_equal [ "failed", { "index" => "error" } ], [ run.status, run.stats ]
    assert_equal "Couldn't read the source: robots.txt unreachable (OpenSSL::SSL::SSLError: certificate verify failed (unable to get local issuer " \
      "certificate)); not crawling arpa-e.energy.gov", run.error
    assert_equal "succeeded", crawl.status, "a rerun that day only skips it"
  end

  test "each project: the organization and ARPA-E's funds link, described as ARPA-E states the award" do
    crawl
    funder, company, link, term = plugin.extract(projects.find_by!(url: SHINE), nil)

    assert_equal({ "name" => "Advanced Research Projects Agency-Energy", "aliases" => [ "ARPA-E" ] }, funder[:payload])
    assert_equal({ "name" => "SHINE Technologies, LLC", "hq_city" => "Janesville", "hq_state" => "WI" }, company[:payload])
    assert_equal "Advanced Research Projects Agency-Energy", link[:payload].dig("from_organization", "name")
    assert_equal [ "award", "4030306", "NEWTON", SHINE ], term[:payload].values_at("term_type", "amount_usd", "program", "external_id")
    assert_match(/\A\d{4}-\d{2}-\d{2}\z/, term[:payload]["starts_on"], "an award needs a start (DealTerm)")
  end

  test "two projects for one lab give the same link wording, each its own award" do
    crawl
    argonne = projects.select { |source| source.content_text.include?("Organization: Argonne National Laboratory") }
    assert_equal 2, argonne.size
    links, terms = argonne.map { |source| plugin.extract(source, nil) }.then { |all| [ all.map { |c| c[2][:payload] }, all.map { |c| c[3][:payload]["external_id"] } ] }
    assert_equal 1, links.uniq.size
    assert_equal 2, terms.uniq.size
  end

  test "a name with its acronym in brackets keeps the acronym as an alias" do
    source = Source.new(url: "https://x", content_text: "Project: X | Organization: Lawrence Livermore National Laboratory (LLNL) | Status: Active")
    assert_equal({ "name" => "Lawrence Livermore National Laboratory", "aliases" => [ "LLNL" ] }, plugin.extract(source, nil)[1][:payload])
  end

  test "DQ's names: trailing acronym to an alias, spaces squished, a mid-name acronym left alone" do
    names = {
      "Idaho National Laboratory (INL)" => { "name" => "Idaho National Laboratory", "aliases" => [ "INL" ] },
      "Princeton Plasma Physics Laboratory (PPPL)  " => { "name" => "Princeton Plasma Physics Laboratory", "aliases" => [ "PPPL" ] },
      "Commonwealth Fusion Systems (CFS)" => { "name" => "Commonwealth Fusion Systems", "aliases" => [ "CFS" ] },
      "General Electric (GE) Global Research" => { "name" => "General Electric (GE) Global Research" }
    }
    names.each do |raw, expected|
      row = { "attributes" => { "fields" => { "title" => "X", "urls" => [ "/programs-and-initiatives/search-all-projects/x" ], "organization" => [ { "attributes" => { "title" => raw } } ] } } }
      _url, line = plugin.send(:project_line, row, "nuclear fusion")
      assert_equal expected, plugin.extract(Source.new(url: "https://x", content_text: line), nil)[1][:payload], raw
    end
  end

  test "an unchanged project's read is refreshed; robots denial needs a person" do
    crawl
    travel 1.day do
      crawl
      assert projects.all? { |source| source.fetched_at.to_date == Date.current }
    end
    travel 2.days do
      stub_request(:get, "https://arpa-e.energy.gov/robots.txt").to_return(body: "User-agent: *\nDisallow: /JSONAPI/\n")
      crawl
      assert Source.find_by!(url: Plugin::API_URL).crawl_needs_human?
    end
  end

  test "a cancelled project proposes nothing" do
    source = Source.new(content_text: "Project: X | Organization: Y Inc | Status: Cancelled | Area: nuclear fission")
    assert_empty plugin.extract(source, nil)
  end

  test "a project without an award amount or a readable release date proposes no award term" do
    source = Source.new(url: "https://x", content_text: "Project: X | Organization: Y Inc | Status: Active | Released: soon | Award: $5 | Area: nuclear fission")
    refute_includes plugin.extract(source, nil).map { |c| c[:kind] }, "deal_term"
  end

  # Johns Hopkins, as ARPA-E's index gave it on 31 Dec 2026 (trimmed).
  test "a project with no release date takes its own start date; one with neither proposes no award" do
    fields = { "title" => "Addressing the Cesium Problem for Negative Hydrogen Ion Sources", "award" => "500,000", "release_date" => nil,
      "location" => "Baltimore, MD", "status" => "Active", "term_start" => "May 22 2026", "term_end" => "May 21 2028",
      "organization" => [ { "attributes" => { "title" => "Johns Hopkins University" } } ], "related_programs" => [ { "fields" => { "title" => "IGNIITE 2025" } } ] }
    waiting = fields.merge("title" => "HORNIG", "award" => nil, "status" => "Selected", "term_start" => nil)
    data = [ fields, waiting ].each_with_index.map { |each, n| { attributes: { fields: each.merge("urls" => [ "/programs-and-initiatives/#{n}" ]) } } }
    stub_request(:get, %r{technology_sub%5D=81}).to_return(body: { data: }.to_json)
    crawl

    active, selected = Array.new(2) { |n| projects.find_by!(url: "https://arpa-e.energy.gov/programs-and-initiatives/#{n}") }
    assert_includes active.content_text, "Started: May 22 2026"
    term = plugin.extract(active, nil).find { |claim| claim[:kind] == "deal_term" }
    assert_equal [ "500000", "2026-05-22" ], term[:payload].values_at("amount_usd", "starts_on")
    assert_equal %w[organization organization relationship], plugin.extract(selected, nil).map { |claim| claim[:kind] }
  end

  test "a project with a release date keeps it, and its stored line doesn't change" do
    body = JSON.parse(file_fixture("arpa_e/fission.json").read)
    body["data"].each { |row| row["attributes"]["fields"]["term_start"] = "Jan 01 2020" }
    stub_request(:get, %r{technology_sub%5D=74}).to_return(body: body.to_json)
    crawl
    assert_empty projects.select { |source| source.content_text.include?("Started:") }
  end

  test "the night's claims match without write errors (29 Oct: awards lacked a start)" do
    crawl
    DataQuality::Stages::Extract.call(plugin:)
    run = DataQuality::Stages::Match.call(plugin:)
    assert_equal 0, run.stats["write_errors"], Candidate.where(status: "needs_review").pluck(:notes).join("\n")
  end

  test "a project extracted before this version is extracted again on its next read" do
    crawl
    source = projects.find_by!(url: SHINE)
    source.update_columns(extracted_sha256: source.content_sha256, extracted_rows_sha256: source.content_sha256)
    Source.find_by!(url: Plugin::API_URL).update_columns(fetched_at: 1.day.ago)
    crawl
    assert_nil source.reload.extracted_sha256
  end

  test "the website ARPA-E lists for an organization, only for a company without one (2 Nov)" do
    row = { "attributes" => { "fields" => { "title" => "X", "urls" => [ "/programs-and-initiatives/search-all-projects/x" ],
      "organization" => [ { "attributes" => { "title" => "Exodys Energy Inc" }, "fields" => { "website" => [ { "uri" => "https://www.exodysenergy.com/" } ] } } ] } } }
    _url, line = plugin.send(:project_line, row, "nuclear fission")
    assert_includes line, "Website: https://www.exodysenergy.com/"
    company = plugin.extract(Source.new(url: "https://x", content_text: line), nil)[1][:payload]
    assert_equal "https://www.exodysenergy.com", company["website"]
    deep = line.sub("https://www.exodysenergy.com/", "https://www.exodysenergy.com/nuclear/team")
    assert_equal "https://www.exodysenergy.com", plugin.extract(Source.new(url: "https://x", content_text: deep), nil)[1][:payload]["website"], "its home page"
    plain = line.sub("https://www.exodysenergy.com/", "http://www.exodysenergy.com/")
    refute plugin.extract(Source.new(url: "https://x", content_text: plain), nil)[1][:payload].key?("website"), "http: skipped (DQ, 3 Nov)"

    Organization.create!(name: "Exodys Energy Inc", website: "https://exodys.example").aliases.find_or_create_by!(alias: "Exodys Energy Inc")
    refute plugin.extract(Source.new(url: "https://x", content_text: line), nil)[1][:payload].key?("website")
  end

  test "no website for a company found by its acronym alias that already has one" do
    llnl = Organization.create!(name: "Lawrence Livermore", website: "https://www.llnl.gov/")
    llnl.aliases.find_or_create_by!(alias: "LLNL")
    line = "Project: X | Organization: Lawrence Livermore National Laboratory (LLNL) | Status: Active | Website: https://www.llnl.gov/x"
    refute plugin.extract(Source.new(url: "https://x", content_text: line), nil)[1][:payload].key?("website")
  end
end
