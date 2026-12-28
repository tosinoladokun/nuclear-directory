require "test_helper"
require_relative "../support/dummy_plugin"

# Who owns each nuclear plant, from EIA-860 (#382): the generator file's
# ownership code and Schedule 4. The zip is built here like EIA's 2025 file
# (checked against the real one, 19 Oct 2026): a title row, the header, one
# row per generator or owner. Vogtle, Calvert Cliffs, Catawba and Kemmerer
# are their real rows, cut to these columns; V. C. Summer's second share is
# changed so its shares don't add up.
class DataQuality::Plugins::EiaOwnersTest < ActiveSupport::TestCase
  include ReviewHelpers
  Plugin = DataQuality::Plugins::EiaOwners
  FILE = "https://www.eia.gov/electricity/data/eia860/xls/eia8602025.zip"
  SOURCE = "#{FILE}#owners".freeze
  GENERATOR_HEADER = [ "Utility ID", "Utility Name", "Plant Code", "Plant Name", "State", "Generator ID", "Technology", "Ownership",
    "Nameplate Capacity (MW)" ].freeze
  OPERABLE = [
    [ "7140", "Georgia Power Co", "649", "Vogtle", "GA", "1", "Nuclear", "J", "1150" ],
    [ "7140", "Georgia Power Co", "649", "Vogtle", "GA", "2", "Nuclear", "J", "1150" ],
    [ "55951", "Constellation Nuclear", "6011", "Calvert Cliffs Nuclear Power Plant", "MD", "1", "Nuclear", "S", "918" ],
    [ "5416", "Duke Energy Carolinas, LLC", "6036", "Catawba", "SC", "1", "Nuclear", "J", "1205.0999999999999" ],
    [ "5416", "Duke Energy Carolinas, LLC", "6036", "Catawba", "SC", "2", "Nuclear", "J", "1205.0999999999999" ],
    [ "17539", "Dominion Energy South Carolina, Inc", "6127", "V C Summer", "SC", "1", "Nuclear", "J", "1029.5999999999999" ],
    [ "195", "Alabama Power Co", "3", "Barry", "AL", "1", "Conventional Steam Coal", "S", "153.1" ]
  ].freeze
  PROPOSED = [ [ "67013", "US SFR Owner LLC", "68635", "Kemmerer Unit 1", "WY", "KU1", "Nuclear", "S", "500" ] ].freeze
  OWNER_HEADER = [ "Utility ID", "Utility Name", "Plant Code", "Plant Name", "State", "Generator ID", "Status", "Owner Name",
    "Owner Street Address", "Owner City", "Owner State", "Owner Zip", "Ownership ID", "Percent Owned" ].freeze
  owner = ->(plant, name, generator, owner_name, owner_id, pct) { [ "1", "Utility", plant, name, "XX", generator, "OP", owner_name, "", "", "", "", owner_id, pct ] }
  OWNERS = [
    *%w[1 2].flat_map do |generator|
      [ owner.("649", "Vogtle", generator, "Georgia Power Co", "7140", "0.45700000000000002"),
        owner.("649", "Vogtle", generator, "Oglethorpe Power Corporation", "13994", "0.3"),
        owner.("649", "Vogtle", generator, "Municipal Electric Authority - (GA)", "13100", "0.22700000000000001"),
        owner.("649", "Vogtle", generator, "Dalton Utilities", "4744", "1.6E-2") ]
    end,
    owner.("6036", "Catawba", "1", "North Carolina Mun Power Agny #1", "13630", "0.75"),
    owner.("6036", "Catawba", "1", "Piedmont Municipal Power Agny", "15028", "0.25"),
    owner.("6036", "Catawba", "2", "Duke Energy Carolinas, LLC", "5416", "0.38490000000000002"),
    owner.("6036", "Catawba", "2", "North Carolina El Member Corp", "13683", "0.61509999999999998"),
    owner.("6127", "V C Summer", "1", "Dominion Energy South Carolina, Inc", "17539", "0.66669999999999996"),
    owner.("6127", "V C Summer", "1", "South Carolina Public Service Authority", "17543", "0.3"),
    owner.("3", "Barry", "1", "Alabama Power Co", "195", "1")
  ].freeze

  # An .xlsx with these sheets: { name => [title, header, *rows] }.
  def workbook(sheets)
    cell = ->(col, r, text) { %(<c r="#{col}#{r}" t="inlineStr"><is><t>#{text.encode(xml: :text)}</t></is></c>) }
    row = ->(r, values) { %(<row r="#{r}">#{values.each_with_index.map { |v, i| cell.(("A".."Z").to_a[i], r, v) unless v.to_s.empty? }.join}</row>) }
    ns = %(xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main")
    Zip::OutputStream.write_buffer do |zip|
      zip.put_next_entry("xl/workbook.xml")
      zip.write(%(<workbook #{ns} xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>) +
        sheets.keys.each_with_index.map { |name, i| %(<sheet name="#{name}" sheetId="#{i + 1}" r:id="rId#{i + 1}"/>) }.join + "</sheets></workbook>")
      zip.put_next_entry("xl/_rels/workbook.xml.rels")
      zip.write(%(<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">) +
        sheets.keys.each_index.map { |i| %(<Relationship Id="rId#{i + 1}" Target="worksheets/sheet#{i + 1}.xml"/>) }.join + "</Relationships>")
      sheets.values.each_with_index do |rows, i|
        zip.put_next_entry("xl/worksheets/sheet#{i + 1}.xml")
        zip.write(%(<worksheet #{ns}><sheetData>#{rows.each_with_index.map { |values, r| row.(r + 1, values) }.join}</sheetData></worksheet>))
      end
    end.string
  end

  def yearly_zip(owners: OWNERS, owner_workbook: true, operable: OPERABLE)
    generators = workbook("Operable" => [ [ "Schedule 3 (Operable)" ], GENERATOR_HEADER, *operable ],
      "Proposed" => [ [ "Schedule 3 (Proposed)" ], GENERATOR_HEADER, *PROPOSED ])
    Zip::OutputStream.write_buffer do |zip|
      zip.put_next_entry("3_1_Generator_Y2025.xlsx")
      zip.write(generators)
      if owner_workbook
        zip.put_next_entry("4___Owner_Y2025.xlsx")
        zip.write(workbook("Ownership" => [ [ "2025 Form EIA-860 Data - Schedule 4, 'Generator Ownership'" ], OWNER_HEADER, *owners ]))
      end
    end.string
  end

  setup do
    stub_request(:get, "https://www.eia.gov/robots.txt").to_return(body: "User-agent: *\nDisallow: /private/\n")
    stub_request(:get, DataQuality::Plugins::EiaPlants::INDEX_URL).to_return(body: %(<a href="xls/eia8602025.zip">2025</a>))
    @file = stub_request(:get, FILE).to_return(body: yearly_zip)
    by = { verification_status: "verified", verified_by: "human:tosin" }
    @vogtle = Facility.create!(name: "Plant Vogtle", eia_plant_id: "649", state: "GA", facility_type: "power_reactor", **by)
    @calvert = Facility.create!(name: "Calvert Cliffs", eia_plant_id: "6011", state: "MD", facility_type: "power_reactor", **by)
    catawba = Facility.create!(name: "Catawba Nuclear Station", eia_plant_id: "6036", state: "SC", facility_type: "power_reactor", **by)
    @catawba1 = Facility.create!(name: "Catawba 1", nrc_docket: "05000413", parent: catawba, **by)
    @catawba2 = Facility.create!(name: "Catawba 2", nrc_docket: "05000414", parent: catawba, **by)
    Facility.create!(name: "V. C. Summer", eia_plant_id: "6127", state: "SC", facility_type: "power_reactor", **by)
    # Georgia Power already owns Vogtle on the site, with a person's decision.
    @georgia_power = Organization.create!(name: "Georgia Power", **by).tap { |org| org.aliases.create!(alias: "Georgia Power") }
    FacilityRelationship.create!(organization: @georgia_power, facility: @vogtle, relationship_type: "owns", ownership_pct: 45.7, **by)
  end

  def plugin = @plugin ||= Plugin.new(fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { }))
  def crawl! = plugin.crawl(CrawlRun.create!(stage: "crawl", source_kind: "eia_owners"))
  def source = Source.find_by!(url: SOURCE)
  def stored = CSV.parse(source.content_text, headers: true).map(&:to_h)
  def links = plugin.extract(source, nil).select { |c| c[:kind] == "facility_relationship" }

  def run!(verifier: PublishEverything.new)
    DataQuality::Pipeline.run("eia_owners", plugin:, only: %w[crawl extract match verify], verifier:)
  end

  def claim(owner, facility)
    Candidate.where(kind: "facility_relationship").find do |c|
      c.payload.dig("organization", "eia_utility_id") == owner && c.payload["facility"].values_at("eia_plant_id", "name").include?(facility)
    end
  end

  test "is the plug-in for eia_owners" do
    assert_instance_of Plugin, DataQuality::Plugin.for("eia_owners")
  end

  test "keeps each nuclear generator's owners: the reporting utility for a sole owner, else Schedule 4's rows" do
    stats = crawl!

    assert_equal [ FILE, "EIA-860 annual generator ownership, 2025" ], [ stats["file"], source.title ]
    assert_equal({ "eia_plant_id" => "6011", "plant_name" => "Calvert Cliffs Nuclear Power Plant", "state" => "MD", "generator_id" => "1",
      "nameplate_mw" => "918", "ownership" => "S", "owner_eia_utility_id" => "55951", "owner_name" => "Constellation Nuclear",
      "percent_owned" => nil }, stored.find { |row| row["eia_plant_id"] == "6011" }, "sole owner: the reporting utility, no share stated")
    vogtle = stored.select { |row| row["eia_plant_id"] == "649" }
    assert_equal %w[4744 4744 7140 7140 13100 13100 13994 13994], vogtle.map { |row| row["owner_eia_utility_id"] }, "an owner's rows together"
    assert_equal %w[0.016 0.227 0.3 0.457], vogtle.map { |row| row["percent_owned"] }.uniq.sort, "without the workbook's float noise"
    assert_equal "1205.1", stored.find { |row| row["eia_plant_id"] == "6036" }["nameplate_mw"]
    assert_includes stored.map { |row| row["eia_plant_id"] }, "68635", "a proposed plant (Kemmerer)"
    assert_not_includes stored.map { |row| row["eia_plant_id"] }, "3", "not the coal plant"
    assert_equal 16, stats["rows"], "Vogtle 8, Calvert Cliffs 1, Catawba 4, Summer 2, Kemmerer 1"
  end

  test "a zip without the ownership workbook needs a human" do
    stub_request(:get, FILE).to_return(body: yearly_zip(owner_workbook: false))

    assert_equal "needs_human", crawl!["snapshot"]
    assert_match "No workbook matching", source.status_reason
  end

  test "proposes one owns claim per owner per plant, with its share, and each owner as a company with its EIA utility ID" do
    crawl!
    candidates = plugin.extract(source, nil)
    vogtle = links.select { |c| c[:payload]["facility"]["eia_plant_id"] == "649" }

    assert_equal({ "Georgia Power Co" => "45.7", "Oglethorpe Power Corporation" => "30", "Municipal Electric Authority - (GA)" => "22.7",
      "Dalton Utilities" => "1.6" }, vogtle.to_h { |c| [ c[:payload].dig("organization", "name"), c[:payload]["ownership_pct"] ] })
    assert_equal({ "organization" => { "name" => "Constellation Nuclear", "eia_utility_id" => "55951" },
      "facility" => { "eia_plant_id" => "6011", "name" => "Calvert Cliffs Nuclear Power Plant" }, "relationship_type" => "owns",
      "ownership_pct" => "100" }, links.find { |c| c[:payload]["facility"]["eia_plant_id"] == "6011" }[:payload])
    companies = candidates.select { |c| c[:kind] == "organization" }
    assert_equal 12, companies.size, "one per owner across the file"
    assert_equal({ "name" => "Oglethorpe Power Corporation", "eia_utility_id" => "13994" },
      companies.find { |c| c[:payload]["eia_utility_id"] == "13994" }[:payload])
    assert candidates.all? { |c| plugin.quote_in_source?(source, c[:quote]) }, "every quote is the stored rows, word for word"
    assert_equal 2, vogtle.first[:quote].lines.size, "an owner's rows for both units"
  end

  test "an owner whose share differs between units is claimed on each unit" do
    crawl!
    catawba = links.reject { |c| c[:payload]["facility"]["eia_plant_id"] }

    assert_equal [ [ "Catawba 1", "13630", "75" ], [ "Catawba 1", "15028", "25" ], [ "Catawba 2", "13683", "61.51" ], [ "Catawba 2", "5416", "38.49" ] ],
      catawba.map { |c| [ c[:payload]["facility"]["name"], c[:payload].dig("organization", "eia_utility_id"), c[:payload]["ownership_pct"] ] }.sort
  end

  test "end to end: shares that don't add up, per-unit claims and a new co-owner wait for a person; a plant's first owner doesn't" do
    run!

    calvert = claim("55951", "6011")
    assert_equal "recommend_publish", calvert.ai_recommendation, "Calvert Cliffs has no owner yet"
    summer = claim("17539", "6127")
    assert summer.status_needs_review?
    assert_match "add up to 96.67% in EIA's file, not 100%", summer.notes
    catawba = claim("13630", "Catawba 1")
    assert catawba.status_needs_review?
    assert_match "different shares for each unit", catawba.notes
    assert_equal @catawba1.id, Directory::Lookup.fact_attributes(type: "FacilityRelationship", id: catawba.subject_id)["facility_id"]
    oglethorpe = claim("13994", "649")
    assert oglethorpe.status_needs_review?
    assert_match "already has published owners", oglethorpe.notes
  end

  test "an owner is found by its EIA utility ID before its name" do
    oglethorpe = Organization.create!(name: "Oglethorpe", eia_utility_id: "13994", verification_status: "verified", verified_by: "human:tosin")
    run!

    company = Candidate.where(kind: "organization").find { |c| c.payload["eia_utility_id"] == "13994" }
    assert_equal [ "Organization", oglethorpe.id ], [ company.subject_type, company.subject_id ]
    assert_match "by EIA utility ID", company.notes
  end

  test "tells the verifier what the file is and what the ownership codes mean" do
    facts = plugin.source_facts(Source.new(url: SOURCE, source_kind: "eia_owners"))

    assert_match "S means the owner named is the utility that reports the generator, and owns it alone", facts
    assert_nil plugin.source_facts(Source.new(url: FILE, source_kind: "eia_plants"))
  end

  FILE_2026 = "https://www.eia.gov/electricity/data/eia860/xls/eia8602026.zip"

  # The next year's release: a new source, an edition after the first.
  def next_year!(year: 2026, **zip)
    file = "https://www.eia.gov/electricity/data/eia860/xls/eia860#{year}.zip"
    stub_request(:get, DataQuality::Plugins::EiaPlants::INDEX_URL).to_return(body: %(<a href="xls/eia860#{year}.zip">#{year}</a>))
    stub_request(:get, file).to_return(body: yearly_zip(**zip))
    Source.where(source_kind: %w[eia_owners eia_860_index]).update_all(fetched_at: 1.day.ago)
    run!
  end

  test "a J or W generator with no Schedule 4 owners is an incomplete file: the last good copy stays" do
    crawl!
    good = source.content_text
    source.update!(fetched_at: 1.day.ago)
    stub_request(:get, FILE).to_return(body: yearly_zip(owners: OWNERS.reject { |row| row[2] == "6127" }))

    assert_equal "needs_human", crawl!["snapshot"]
    assert_match "Schedule 4 lists no owners for V C Summer generator 1", source.reload.status_reason
    assert_equal good, source.content_text
  end

  test "an owner found by name whose stored EIA utility ID differs goes to review, never over the stored ID" do
    @georgia_power.update!(eia_utility_id: "9999")
    run!

    company = Candidate.where(kind: "organization").find { |c| c.payload["eia_utility_id"] == "7140" }
    assert company.status_needs_review?, company.notes
    assert_match "9999", company.notes
    assert_equal "9999", @georgia_power.reload.eia_utility_id
  end

  test "next year's file updates a share an earlier year's file backs, instead of being held as another page" do
    run!
    calvert = claim("55951", "6011")
    DataQuality::Review.approve([ calvert.id ], by: "human:tosin")
    link = FacilityRelationship.find(calvert.reload.subject_id)
    assert_equal 100, link.ownership_pct.to_i

    shared = OPERABLE.map { |row| row[2] == "6011" ? row.dup.tap { |r| r[7] = "J" } : row }
    owners = OWNERS + [ owner_row("6011", "Calvert Cliffs Nuclear Power Plant", "1", "Constellation Nuclear", "55951", "0.5"),
      owner_row("6011", "Calvert Cliffs Nuclear Power Plant", "1", "Another Utility", "424242", "0.5") ]
    next_year!(owners:, operable: shared)

    update = Candidate.where(source: Source.find_by!(url: "#{FILE_2026}#owners")).find { |c| c.kind == "facility_relationship" &&
      c.payload.dig("organization", "eia_utility_id") == "55951" && c.payload.dig("facility", "eia_plant_id") == "6011" }
    assert_equal link.id, update.subject_id, "attached to the link 2025 backs, not held as another page"
    # The share was approved unedited from EIA's own file, so EIA's newer
    # file may update it (a share a person typed would go to review).
    assert_equal "recommend_publish", update.ai_recommendation, update.notes
    assert_no_match(/another page/i, update.notes.to_s)
    DataQuality::Review.approve([ update.id ], by: "human:tosin")
    assert_equal 50, link.reload.ownership_pct.to_i
  end

  test "an owner that leaves next year's file is flagged for review, not unpublished" do
    run!
    approve_recommended
    calvert = FacilityRelationship.find(claim("55951", "6011").subject_id)
    assert calvert.verified?

    # Calvert Cliffs leaves; Catawba too (its owner names wait for a person,
    # which rightly keeps a read incomplete). Kemmerer's site isn't in the
    # directory, which doesn't.
    # Removing Catawba drops its four owner companies as well, past the
    # broken-file guard (a quarter of what's supported); the real file
    # changes far less from year to year.
    plugin.define_singleton_method(:max_dropped_share) { |_source| 1.0 }
    next_year!(operable: OPERABLE.reject { |row| %w[6011 6036].include?(row[2]) }, owners: OWNERS.reject { |row| row[2] == "6036" })

    dropped = Candidate.find_by(review_origin: "dropped", subject_type: "FacilityRelationship", subject_id: calvert.id)
    assert dropped&.status_needs_review?, "flagged on the 2026 file"
    assert_match "No longer in", dropped.notes
    assert calvert.reload.verified?, "still published until a person decides"
    assert_equal SOURCE, dropped.source.url, "on the 2025 file that last stated it"

    # A third year without it: no second review item while that one is open.
    next_year!(year: 2027, operable: OPERABLE.reject { |row| %w[6011 6036].include?(row[2]) }, owners: OWNERS.reject { |row| row[2] == "6036" })
    assert_equal 1, Candidate.where(review_origin: "dropped", subject_type: "FacilityRelationship", subject_id: calvert.id).count

    # Keeping it cites the 2025 file again, never a newer one without the row.
    DataQuality::Review.approve([ dropped.id ], by: "human:tosin")
    assert_equal [ SOURCE ], calvert.evidence.map { |row| row.source.url }.uniq
  end

  test "a second EIA utility ID always goes to a person, even when the first came from EIA's own file" do
    @georgia_power.update!(eia_utility_id: nil)
    run!
    company = Candidate.where(kind: "organization").find { |c| c.payload["eia_utility_id"] == "7140" }
    DataQuality::Review.approve([ company.id ], by: "human:tosin") # unedited, from EIA: the pipeline's write
    assert_equal "7140", @georgia_power.reload.eia_utility_id

    renamed = OWNERS.map { |row| row[12] == "7140" ? row.dup.tap { |r| r[12] = "7141" } : row }
    next_year!(owners: renamed)

    second = Candidate.where(kind: "organization").find { |c| c.payload["eia_utility_id"] == "7141" }
    assert second.status_needs_review?, [ second.status, second.notes ].inspect
    assert_equal "7140", @georgia_power.reload.eia_utility_id
  end

  test "a share that isn't a number makes the file unreadable: the last good copy stays" do
    crawl!
    good = source.content_text
    source.update!(fetched_at: 1.day.ago)
    stub_request(:get, FILE).to_return(body: yearly_zip(owners: OWNERS.map { |row| row[2] == "6127" ? row.dup.tap { |r| r[13] = "N/A" } : row }))

    assert_equal "needs_human", crawl!["snapshot"]
    assert_match '"N/A" isn\'t a number', source.reload.status_reason
    assert_equal good, source.content_text
  end

  test "a failed read of the EIA-860 page is reported though its cached copy finds the file" do
    crawl!
    Source.find_by!(url: DataQuality::Plugins::EiaPlants::INDEX_URL).update!(fetched_at: 1.day.ago)
    stub_request(:get, DataQuality::Plugins::EiaPlants::INDEX_URL).to_return(status: 503)

    stats = crawl!
    assert_equal [ "error", FILE ], stats.values_at("index", "file")
  end

  test "a dropped owner keeps the share a person approved, not a later proposal nobody decided" do
    run!
    approve_recommended # Calvert Cliffs at 100%, and Constellation itself
    link = FacilityRelationship.find(claim("55951", "6011").subject_id)
    assert link.verified?

    # 2026 proposes 50%, and nobody decides it.
    shared = OPERABLE.map { |row| row[2] == "6011" ? row.dup.tap { |r| r[7] = "J" } : row }
    next_year!(owners: OWNERS + [ owner_row("6011", "Calvert Cliffs Nuclear Power Plant", "1", "Constellation Nuclear", "55951", "0.5"),
      owner_row("6011", "Calvert Cliffs Nuclear Power Plant", "1", "Another Utility", "424242", "0.5") ], operable: shared)
    # 2027 leaves Calvert Cliffs out.
    plugin.define_singleton_method(:max_dropped_share) { |_source| 1.0 }
    next_year!(year: 2027, operable: OPERABLE.reject { |row| %w[6011 6036].include?(row[2]) }, owners: OWNERS.reject { |row| row[2] == "6036" })

    dropped = Candidate.find_by!(review_origin: "dropped", subject_type: "FacilityRelationship", subject_id: link.id)
    assert_equal "100", dropped.payload["ownership_pct"].to_s.sub(/\.0+\z/, "")
    DataQuality::Review.approve([ dropped.id ], by: "human:tosin")
    assert_equal 100, link.reload.ownership_pct.to_i, "keeping it keeps the approved share"
  end

  def owner_row(plant, name, generator, owner_name, owner_id, pct)
    [ "1", "Utility", plant, name, "XX", generator, "OP", owner_name, "", "", "", "", owner_id, pct ]
  end

  test "a first read adds at most plants_per_night new plants a night; the rest come on later nights (DQ, 19 Nov)" do
    @plugin = Plugin.new(fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { }), plants_per_night: 1)
    DataQuality::Pipeline.run("eia_owners", plugin:, only: %w[crawl extract])
    first = Candidate.where(kind: "facility_relationship").pluck(Arel.sql("payload->'facility'->>'eia_plant_id'")).compact.uniq
    assert_equal 1, first.size

    source.update_columns(fetched_at: 2.days.ago)
    DataQuality::Pipeline.run("eia_owners", plugin:, only: %w[crawl extract])
    second = Candidate.where(kind: "facility_relationship").pluck(Arel.sql("payload->'facility'->>'eia_plant_id'")).compact.uniq
    assert_equal 2, second.size, "the next plant the next night, the first one kept"
  end

  # #996: 13 unplaced owners got a new company claim every night, all from one file.
  def read_again!
    source.update_columns(extracted_sha256: nil, extracted_rows_sha256: nil)
    DataQuality::Pipeline.run("eia_owners", plugin:, only: %w[extract])
  end

  def companies(eia_id) = Candidate.where(kind: "organization").select { |c| c.payload["eia_utility_id"] == eia_id }

  test "a second night's read adds no company claim for an owner whose claim is still open (#996)" do
    DataQuality::Pipeline.run("eia_owners", plugin:, only: %w[crawl extract])
    waiting = companies("13994").sole
    waiting.update!(status: "needs_review", review_origin: "match", notes: "No company found")
    others = Candidate.where(kind: "organization").count

    read_again!

    assert_equal [ waiting.id ], companies("13994").map(&:id), "Oglethorpe still has one claim, the first"
    assert_equal others, Candidate.where(kind: "organization").count, "nor does any other owner get a second"
  end

  test "an open claim under the same name with no EIA utility ID is the same owner (#996)" do
    DataQuality::Pipeline.run("eia_owners", plugin:, only: %w[crawl extract])
    waiting = companies("13994").sole
    waiting.update!(status: "needs_review", review_origin: "match", payload: waiting.payload.except("eia_utility_id").merge("name" => "OGLETHORPE POWER CORPORATION."))

    read_again!

    assert_empty companies("13994"), "the name matched as the directory normalises it"
  end

  test "an owner rejected yesterday isn't proposed again today; a copy closed as a duplicate doesn't block (#996, DQ)" do
    DataQuality::Pipeline.run("eia_owners", plugin:, only: %w[crawl extract])
    rejected = companies("13994").sole
    rejected.update!(status: "rejected", notes: "Out of scope: a utility with no nuclear role of its own")
    companies("13100").sole.update!(status: "rejected", notes: "Data Quality closed it: Duplicate of claim 5267: same EIA utility ID")

    read_again!

    assert_equal [ rejected.id ], companies("13994").map(&:id), "a person's No wins over a later read"
    assert_equal %w[new rejected], companies("13100").map(&:status).sort, "a duplicate's close isn't a decision on the owner"
  end

  test "a merged company claim doesn't stop a new one, and another owner still gets its own (#996)" do
    DataQuality::Pipeline.run("eia_owners", plugin:, only: %w[crawl extract])
    georgia = companies("7140").sole
    georgia.update_columns(status: "merged", subject_type: "Organization", subject_id: @georgia_power.id)
    companies("13100").sole.update!(status: "needs_review", review_origin: "match")
    other_id = companies("13100").sole.payload.merge("eia_utility_id" => "99999")
    assert_nil plugin.waiting_claim({ kind: "organization", payload: other_id }, Candidate.where(kind: "organization").to_a),
      "the same name under another EIA utility ID is another owner"

    read_again!

    assert_equal %w[merged new], companies("7140").map(&:status).sort, "a settled claim doesn't block"
    assert_equal 1, companies("13100").size
    assert_equal 1, companies("4744").size, "Dalton Utilities, never waiting, is proposed again"
  end

  test "a claim kept waiting is seen by this read: it quotes the row as it reads now (#996, Copilot)" do
    DataQuality::Pipeline.run("eia_owners", plugin:, only: %w[crawl extract])
    waiting = companies("13994").sole
    waiting.update!(status: "needs_review", review_origin: "match", quote: "an older row")
    old_run = waiting.crawl_run_id

    read_again!

    waiting.reload
    assert_equal [ waiting.id ], companies("13994").map(&:id)
    assert plugin.quote_in_source?(source, waiting.quote), "the quote is the file's row as it reads now"
    assert_operator waiting.crawl_run_id, :>, old_run, "it belongs to this read, so the dropped check counts it"
  end

  test "a claim matched to a company doesn't hold back the next read's: Match keeps one per fact (#996, Copilot)" do
    DataQuality::Pipeline.run("eia_owners", plugin:, only: %w[crawl extract])
    companies("7140").sole.update_columns(status: "matched", subject_type: "Organization", subject_id: @georgia_power.id)

    read_again!

    assert_equal 2, companies("7140").size, "the new read's claim goes on to Match, which settles the pair"
  end

  def unit_claims = Candidate.where(kind: "facility_relationship").order(:id).to_a.select { |c| c.payload["facility"]["eia_plant_id"].nil? }

  test "a plant claimed by unit counts as proposed, so the next night doesn't read the file again" do
    run!
    count = Candidate.count
    source.update_columns(fetched_at: 2.days.ago)

    DataQuality::Pipeline.run("eia_owners", plugin:, only: %w[crawl])

    assert_predicate source.extracted_sha256, :present?
    DataQuality::Pipeline.run("eia_owners", plugin:, only: %w[extract])
    assert_equal count, Candidate.count
  end

  test "an owns row identical to one still open, or rejected, isn't added again; a published one is read again" do
    run!
    open, rejected, published = unit_claims
    rejected.update_columns(status: "rejected", notes: "Wrong unit")
    published.update_columns(status: "merged")

    read_again!

    same = ->(claim) { unit_claims.count { |other| other.payload == claim.payload } }
    assert_equal [ 1, 1, 2 ], [ same.(open), same.(rejected), same.(published) ]
    assert_equal Candidate.maximum(:crawl_run_id), open.reload.crawl_run_id, "the open one is seen by this read"
  end

  test "an open dropped item doesn't hold back its row when the file lists it again (Copilot)" do
    run!
    published = unit_claims.first
    published.update_columns(status: "merged")
    dropped = published.dup.tap { |c| c.update!(status: "needs_review", review_origin: "dropped") }

    read_again!

    again = unit_claims.select { |c| c.payload == published.payload && c.id > dropped.id }
    assert_equal 1, again.size, "read again, so it's reconfirmed and can be flagged if it goes later"
  end

  test "the nightly job closes the copies earlier nights added, keeping the one a person touched, else the first" do
    run!
    first = unit_claims.first
    # As in production: a unit the directory has no exact name for, so the claim is on no record.
    first.update_columns(subject_type: nil, subject_id: nil)
    assert first.status_needs_review?
    copy = first.dup.tap(&:save!)
    reopened = first.dup.tap { |c| c.update!(reopenings: [ { "by" => "human:tosin" } ]) }
    source.update_columns(fetched_at: 2.days.ago)

    DataQuality::Pipeline.run("eia_owners", plugin:, only: %w[crawl])

    assert_equal %w[rejected rejected needs_review], [ first, copy, reopened ].map { |c| c.reload.status }
    assert_equal "Duplicate of claim #{reopened.id}: the same EIA-860 owner row, re-added by each daily crawl", copy.notes
  end

  test "a rejected row held back still counts as seen on its record, without touching its Undo stamp (DQ)" do
    run!
    calvert = claim("55951", "6011")
    calvert.update_columns(status: "rejected", notes: "Said no", updated_at: 1.minute.ago)
    before = calvert.reload.attributes.slice("updated_at", "crawl_run_id", "quote")

    read_again!

    calvert.reload
    assert_equal Candidate.maximum(:crawl_run_id), calvert.crawl_run_id, "part of this read, so its owner isn't flagged as dropped"
    assert_equal before.except("crawl_run_id"), calvert.attributes.slice("updated_at", "quote")
    assert_operator calvert.crawl_run_id, :>, before["crawl_run_id"]
  end

  # A unit claim on no record, as in production, and copies of it from earlier nights.
  def claim_and_copies(count)
    run!
    first = unit_claims.first
    first.update_columns(subject_type: nil, subject_id: nil)
    [ first, Array.new(count) { first.dup.tap(&:save!) } ]
  end

  def close!
    source.update_columns(fetched_at: 2.days.ago)
    DataQuality::Pipeline.run("eia_owners", plugin:, only: %w[crawl])
  end

  test "a copy Data Quality reviewed or acted on isn't closed, and it's the one kept (Copilot)" do
    first, (recommended, acted, plain) = claim_and_copies(3)
    recommended.update_columns(dq_recommendation: "reject", dq_reason: "wrong unit", dq_by: "agent:dq", dq_at: Time.current, dq_payload_sha256: "sha")
    DqAction.create!(candidate: acted, action: "recommend", reason: "looked at it", before: {}, by: "agent:dq")

    close!

    assert_equal %w[rejected needs_review needs_review rejected], [ first, recommended, acted, plain ].map { |c| c.reload.status }
    assert_match "Duplicate of claim #{recommended.id}:", first.notes
  end

  test "the kept claim takes a copy's quote when the file no longer has its own (Copilot)" do
    first, copies = claim_and_copies(1)
    copy = copies.first
    current = first.quote
    first.update_columns(quote: "an older row")

    close!

    assert_equal [ "needs_review", current, "rejected" ], [ first.reload.status, first.quote, copy.reload.status ]
    assert plugin.quote_in_source?(source, first.quote)
  end

  # As in production (St. Lucie, 27 Dec 2026): the unit isn't found by EIA's name, so the claim waits on no record while
  # each night adds a copy. The copies are closed, then a person places the first and approves it.
  def approved_after_its_copies_closed
    [ @catawba1, @catawba2 ].each { |unit| unit.update!(name: "#{unit.name.sub('Catawba', 'Catawba Nuclear Station, Unit')}") }
    run!
    waiting = unit_claims.first
    copy = waiting.dup.tap { |c| c.update!(crawl_run: CrawlRun.create!(stage: "extract", source_kind: "eia_owners")) }
    close!
    assert_equal %w[needs_review rejected], [ waiting, copy ].map { |c| c.reload.status }
    owner = Organization.create!(name: waiting.payload.dig("organization", "name"), verification_status: "verified", verified_by: "human:tosin")
    link = FacilityRelationship.create!(organization: owner, facility: @catawba1, relationship_type: "owns",
      ownership_pct: waiting.payload["ownership_pct"], verification_status: "verified", verified_by: "human:tosin")
    waiting.update_columns(status: "merged", subject_type: "FacilityRelationship", subject_id: link.id)
    plugin.define_singleton_method(:max_dropped_share) { |_source| 1.0 }
    [ waiting, link ]
  end

  def match! = DataQuality::Pipeline.run("eia_owners", plugin:, only: %w[match])
  def dropped_for(link) = Candidate.where(review_origin: "dropped", subject_type: "FacilityRelationship", subject_id: link.id)

  test "an owner just approved isn't flagged as no longer listed while its row is still in the file (DQ, 27 Dec)" do
    _, link = approved_after_its_copies_closed

    match!

    assert_empty dropped_for(link)
  end

  test "an owner whose row has left the file is still flagged, though its claim isn't in the latest read" do
    claim, link = approved_after_its_copies_closed
    claim.update_columns(quote: "a row the file no longer has")

    match!

    assert_equal 1, dropped_for(link).count
  end

  test "a flag closed as a mistake doesn't stop a later, real one; one a person decided does" do
    claim, link = approved_after_its_copies_closed
    claim.update_columns(quote: "a row the file no longer has")
    match!
    flag = dropped_for(link).sole
    flag.update!(status: "rejected", notes: "Tosin kept it")
    match!
    assert_equal 1, dropped_for(link).count, "decided once"

    flag.update!(notes: "#{DataQuality::Stages::Match::FLAGGED_BY_MISTAKE}: its row was still in the file")
    match!
    assert_equal 2, dropped_for(link).count
  end
end
