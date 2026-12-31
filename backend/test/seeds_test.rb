require "test_helper"

class SeedsTest < ActiveSupport::TestCase
  COUNTED = %w[Organization OrganizationAlias OrganizationRole OrganizationTechnology Facility Relationship
    FacilityRelationship Source Evidence Role Technology].map { |model| "#{model}.count" }

  def load_seeds
    silence_warnings { load Rails.root.join("db/seeds.rb") }
  end

  # What the seed files say should load, counted from the YAML itself, so a
  # seed PR adds its files without editing a number here (and two seed PRs
  # never conflict on one). Each fact once: the same role, link or plant link
  # stated in two files is one row.
  class Expected
    def initialize
      @files = Dir[Rails.root.join("db/seeds/organizations/*.yml")].sort
        .to_h { |path| [ File.basename(path, ".yml"), YAML.safe_load_file(path, permitted_classes: [ Date ]) ] }
      @plants = YAML.safe_load_file(Rails.root.join("db/seeds/facilities.yml"), permitted_classes: [ Date ])["facilities"]
    end

    def organizations = @files.size
    def roles = each_file("roles") { |slug, item| [ item["key"], item["subtype"] ].compact.map { |key| [ slug, key ] } }.uniq.size
    def technologies = each_file("technologies") { |slug, item| [ [ slug, item["key"] ] ] }.uniq.size
    # A company link stated pending in any file waits, and isn't counted as verified.
    def relationships
      links = each_file("relationships") { |slug, item| [ [ [ item["type"], slug, slug_of(item["to"]) ], item["pending"] ] ] }.group_by(&:first)
      links.count { |_, rows| rows.none?(&:last) }
    end
    # Each site and each unit once. A unit given with its site ("site:
    # Indian Point") is its own record under that site, and the site is one
    # too, even when they share a name (Callaway). A plain name that is one of
    # those sites or units is the same record (a standalone plant later taken
    # in as the unit).
    def facilities
      key = ->(name) { name.to_s.strip.downcase }
      items = each_file("facilities") { |_, item| [ item ] }
      units = items.select { |item| item["site"].present? }.map { |item| [ key.(item["name"]), key.(item["site"]) ] }.uniq
      sites = units.map(&:last).uniq
      plain = (items.reject { |item| item["site"].present? }.map { |item| key.(item["name"]) } + @plants.map { |plant| key.(plant["name"]) }).uniq
      units.size + sites.size + plain.count { |name| !sites.include?(name) && units.none? { |unit, _| unit == name } }
    end
    # An other name that normalizes to the plant's own name (only case or
    # punctuation differs, e.g. "James A Fitzpatrick") isn't stored as an alias.
    def facility_aliases
      @plants.sum { |plant| Array(plant["other_names"]).count { |name| FacilityAlias.normalize(name) != FacilityAlias.normalize(plant["name"]) } }
    end

    # [verified, pending]: a link stated pending in any file waits.
    def plant_links
      links = each_file("facilities") { |slug, item| [ [ [ slug, item["type"], item["name"] ], item["pending"] ] ] }.group_by(&:first)
      pending = links.count { |_, rows| rows.any?(&:last) }
      [ links.size - pending, pending ]
    end

    private
      def each_file(key, &block) = @files.flat_map { |slug, doc| Array(doc[key]).flat_map { |item| block.call(slug, item) } }

      # A link names the other company by name or alias; its file is its identity.
      def slug_of(name)
        @slugs ||= @files.flat_map { |slug, doc| [ doc["name"], *Array(doc["aliases"]) ].map { |each| [ OrganizationAlias.normalize(each.to_s), slug ] } }.to_h
        @slugs.fetch(OrganizationAlias.normalize(name.to_s), name)
      end
  end

  # Production was first seeded from these files (main at #100, 2026-10-09);
  # every later seed must load on top of them, as a re-seed does.
  test "the current seed loads on top of the seed production started with" do
    load_seeds
    LicensingStage.destroy_all # a stage holds its plant
    Organization.destroy_all
    Facility.destroy_all
    Seed::OrganizationLoader.new(file_fixture("seed_at_launch/organizations").to_s, facilities: nil).load!
    assert Organization.exists?(slug: "urenco-usa"), "the old seed had Urenco USA as its own company"

    assert_empty Seed::OrganizationLoader.new(Rails.root.join("db/seeds/organizations")).collisions
    load_seeds

    urenco = Organization.find_by!(slug: "urenco")
    assert Organization.find_by!(slug: "urenco-usa").unpublished?, "merged into Urenco"
    assert_equal urenco.id, Directory::Lookup.organization(name: "Urenco USA").id
    # The legal name stays as an alias once a quote names it (Oklo's 10-Q).
    assert_equal [ "Meta", "Meta Platforms, Inc." ], Organization.find_by!(slug: "meta-platforms").aliases.pluck(:alias).sort
  end

  # Bing wants 120 to 160 characters on every profile; the descriptions are generated, so check the whole seed.
  test "every published company and plant on the seed data has a 120 to 160 character description" do
    load_seeds
    helper = Class.new(ActionView::Base) { include DirectoryHelper }.empty
    rows = Organization.order(:id).filter_map { |org| (profile = CompanyProfile.find(org.slug)) && helper.company_description(profile) }
    rows += Facility.order(:id).filter_map { |site| (profile = PlantProfile.find(site.slug)) && helper.plant_description(profile) }

    assert_operator rows.size, :>, 200
    assert_empty rows.reject { |line| (120..160).cover?(line.length) }.map { |line| "#{line.length}: #{line}" }
    assert_empty rows.grep(/…|\.\.(?!\.)|Under construction \w+ plant/)
  end

  # The nightly data check's most serious checks (#277), so a seed change can't add a duplicate, owners over 100% or a
  # fact with no quote.
  test "the seed data has nothing the nightly check calls serious" do
    load_seeds

    found = DataAudit.look.serious.transform_values { |refs| refs.map { |type, id| type.constantize.find(id) } }
    assert_empty found.transform_values { |records| records.map { |record| "#{record.class} #{record.try(:name) || record.id}" } }
  end

  test "seeds roles and technologies" do
    load_seeds

    assert Role.find_by!(key: "reactor_vendor").description.present?
    assert_match "nuclear batteries", Role.find_by!(key: "components").description
    assert_equal Role.find_by!(key: "coolant"), Role.find_by!(key: "molten_salt").parent
    assert_equal Role.find_by!(key: "fuel"), Role.find_by!(key: "enrichment").parent
    assert_equal Technology.find_by!(key: "fission"), Technology.find_by!(key: "smr").parent
    assert_nil Technology.find_by!(key: "fusion").parent
  end

  test "a site named only through site:, and a unit that shares its name, count as two facilities" do
    expected = Expected.new
    files = { "ameren" => { "name" => "Ameren", "facilities" => [ { "name" => "Callaway", "site" => "Callaway" } ] },
      "other" => { "name" => "Other", "facilities" => [ { "name" => "Indian Point 2", "site" => "Indian Point" }, { "name" => "Indian Point 2" } ] } }
    expected.instance_variable_set(:@files, files)
    expected.instance_variable_set(:@plants, [ { "name" => "Indian Point" } ])

    assert_equal 4, expected.facilities, "Callaway site and unit; Indian Point and its unit 2, named plainly too"
  end

  test "an other name that only changes case or punctuation isn't counted as an alias" do
    expected = Expected.new
    expected.instance_variable_set(:@plants, [ { "name" => "James A. FitzPatrick", "other_names" => [ "James A Fitzpatrick", "FitzPatrick Nuclear Power Plant" ] } ])

    assert_equal 1, expected.facility_aliases
  end

  test "the expected counts are read from the seed files, and aren't empty" do
    expected = Expected.new
    assert_operator expected.organizations, :>, 100
    assert_operator expected.relationships, :>, 50
    assert_operator expected.plant_links.sum, :>, 50
  end

  test "loads the hand-checked organizations as verified facts with evidence" do
    load_seeds

    expected = Expected.new
    assert_equal expected.organizations, Organization.verified.count
    assert_equal expected.roles, OrganizationRole.verified.count
    assert_equal expected.technologies, OrganizationTechnology.verified.count
    # Each operator company the NRC list row named carries that row as its own evidence.
    %w[ameren-ue arizona-public-service-co dte-electric-company duke-energy-florida duke-energy energy-harbor-nuclear-corp firstenergy-nuclear-operating-co indiana-michigan-power-co nebraska-public-power-district northern-states-power-company-minnesota pacific-gas-electric-co pseg-nuclear-llc southern-nuclear-operating-co stp-nuclear-operating-co susquehanna-nuclear-llc wolf-creek-nuclear-operating-corp].each do |slug|
      assert Organization.find_by!(slug:).evidence.any?, "#{slug} has no quoted evidence"
    end
    # A company the NRC decommissioning crawl found carries its NRC identity quote on its own record.
    %w[adp-cr3 kewaunee-solutions-inc northstar-vallecitos-llc-nsv tmi-2-solutions].each do |slug|
      assert Organization.find_by!(slug:).evidence.any?, "#{slug} has no quoted evidence"
    end
    assert_equal expected.relationships, Relationship.verified.count
    assert_equal expected.facilities, Facility.verified.count
    # Plant links marked pending wait for a direct quote (owns/operates not stated by the source).
    assert_equal expected.plant_links, [ FacilityRelationship.verified.count, FacilityRelationship.pending.count ]
    assert_equal expected.facility_aliases, FacilityAlias.count
    assert_equal "Kemmerer Unit 1", Directory::Lookup.facility(name: "Kemmerer Unit 1 (Natrium)")&.name, "found by its other name"
    assert_equal [ "human:tosin" ], Relationship.verified.distinct.pluck(:verified_by)
    assert_equal [ 1 ], OrganizationRole.distinct.pluck(:confidence)

    georgia_power = Directory::Lookup.organization(name: "Georgia Power Company")
    southern = Directory::Lookup.organization(name: "Southern Company")
    link = Relationship.find_by!(from_organization_id: georgia_power.id, to_organization_id: southern.id)
    assert link.subsidiary_of?
    assert_equal "human", link.evidence.sole.found_by
    assert_match "Georgia Power", link.evidence.sole.quote
  end

  test "loads the fuel chain from the gap research" do
    load_seeds

    mill = Facility.find_by!(name: "White Mesa Mill")
    assert mill.mill?
    assert mill.operating?, "a later mention without status doesn't blank it"
    assert_equal "UT", mill.state

    converdyn = Directory::Lookup.organization(name: "ConverDyn")
    solstice = Directory::Lookup.organization(name: "Solstice Advanced Materials")
    # A joint venture of Solstice and General Atomics: Tosin took "subsidiary of Solstice" off on 28 Dec 2026.
    assert_not Relationship.exists?(from_organization_id: converdyn.id, to_organization_id: solstice.id,
      relationship_type: "subsidiary_of")
    assert_includes Organization.find(converdyn.id).roles.pluck(:key), "conversion"
  end

  test "Urenco USA is part of Urenco (one company per brand)" do
    load_seeds

    urenco = Directory::Lookup.organization(name: "Urenco USA")
    assert_equal "Urenco", urenco.name
    eunice = Facility.find_by!(name: "Urenco USA enrichment facility")
    assert_equal [ "Urenco" ], eunice.organizations.pluck(:name)
    assert_not Relationship.subsidiary_of.exists?(from_organization_id: urenco.id)
  end

  test "Plant Vogtle is one site-level record covering every unit" do
    load_seeds

    vogtle = Facility.find_by!(name: "Plant Vogtle")
    assert_nil Facility.find_by(name: "Plant Vogtle Units 3 & 4")
    links = vogtle.facility_relationships.includes(:organization).to_h { |link| [ link.organization.slug, link ] }
    assert links["georgia-power"].owns?
    assert links["westinghouse-electric-company"].vendor_for?
    assert_match "Units 3 and 4", links["westinghouse-electric-company"].description
  end

  test "companies are named by brand, with the legal name kept" do
    load_seeds

    westinghouse = Organization.find_by!(slug: "westinghouse-electric-company")
    assert_equal [ "Westinghouse", "Westinghouse Electric Company LLC" ], [ westinghouse.name, westinghouse.legal_name ]
    assert_equal westinghouse.id, Directory::Lookup.organization(name: "Westinghouse Electric Company LLC").id
    assert_equal "X-energy", Directory::Lookup.organization(name: "X-Energy, Inc.").name
  end

  test "plant details carry their own sources, and co-owners their stakes" do
    load_seeds

    hermes = Facility.find_by!(name: "Hermes 2")
    assert_equal [ "power_reactor", "under_construction", "Oak Ridge", "TN" ],
      hermes.slice(:facility_type, :status, :city, :state).values
    assert hermes.evidence.count >= 4, "one evidence row per sourced field"

    # A city only where a source says the site is in it (#225); "near" a town isn't a city.
    assert_equal [ "Palo", "IA" ], Facility.find_by!(name: "Duane Arnold Energy Center").slice(:city, :state).values
    assert_nil Facility.find_by!(name: "White Mesa Mill").city, "its source says only near Blanding"

    vogtle = Facility.find_by!(name: "Plant Vogtle")
    shares = vogtle.facility_relationships.owns.includes(:organization).to_h { |l| [ l.organization.name, l.ownership_pct.to_f ] }
    assert_equal({ "Georgia Power" => 45.7, "Oglethorpe Power" => 30.0, "MEAG Power" => 22.7, "Dalton Utilities" => 1.6 }, shares)
    assert_match "Units 3 and 4", vogtle.facility_relationships.owns.first.description

    doe = Organization.find_by!(slug: "us-department-of-energy")
    assert_equal [ "Advanced Test Reactor", "American Centrifuge Plant", "High Flux Isotope Reactor" ],
      doe.facility_relationships.owns.joins(:facility).pluck("facilities.name").sort
    # Tosin, 2026-10-10: links whose quote doesn't state ownership wait in review.
    assert_equal [ "American Centrifuge Plant" ], doe.facility_relationships.owns.verified.joins(:facility).pluck("facilities.name")
    assert_equal [ "Advanced Test Reactor", "High Flux Isotope Reactor" ],
      doe.facility_relationships.owns.pending.joins(:facility).pluck("facilities.name").sort
    # Long Mott Energy's unsupported owns link was dropped (#322); it's a project developer instead.
    long_mott = Organization.find_by!(slug: "long-mott-energy")
    assert_empty long_mott.facility_relationships
    assert_equal [ "project_developer" ], long_mott.roles.pluck(:key)
  end

  test "DOE-funded companies carry sourced categories; new category keys exist (#322)" do
    load_seeds

    assert_equal %w[components fuel], Organization.find_by!(name: "BWXT").roles.pluck(:key).sort
    assert_equal [ "waste_decommissioning" ], Organization.find_by!(name: "NAC International").roles.pluck(:key)
    nfs = Organization.find_by!(name: "Nuclear Fuel Services")
    assert_equal "BWXT", Relationship.find_by!(from_organization: nfs, relationship_type: "subsidiary_of").to_organization.name
    alabama = Organization.find_by!(name: "Alabama Power")
    assert_equal [ "Joseph M Farley" ], alabama.facility_relationships.owns.joins(:facility).pluck("facilities.name")
    assert_equal alabama.id, Directory::Lookup.organization(name: "Alabama Power Co").id, "EIA's spelling still finds it"
    assert_equal [ "utility" ], alabama.roles.pluck(:key)
    assert_equal %w[components isotopes research_organization university waste_decommissioning], Role.where(key: %w[components isotopes waste_decommissioning university research_organization]).pluck(:key).sort
  end

  test "the approved #63 calls: descriptions and HQs, no NRC description; Bernhard an investor since 16 Oct" do
    load_seeds

    centrus = Organization.find_by!(slug: "centrus-energy")
    assert_match "enriched uranium", centrus.description
    assert_equal [ "Bethesda", "MD" ], [ centrus.hq_city, centrus.hq_state ]

    nrc = Organization.find_by!(slug: "us-nuclear-regulatory-commission")
    assert_nil nrc.description
    assert_equal [ "Rockville", "MD" ], [ nrc.hq_city, nrc.hq_state ]
    # Tosin reversed #63 on 16 Oct 2026: it owns Allied Power, a nuclear services company.
    assert_equal [ "venture_capital" ], Organization.find_by!(slug: "bernhard-capital-partners").roles.pluck(:key)
  end

  test "CFS, Google and Eni share one ARC facility, and Dominion owns only the site, so has no link to the plant" do
    load_seeds

    arc = Facility.find_by!(name: "Fall Line Fusion Power Station")
    links = arc.facility_relationships.includes(:organization).to_h { |link| [ link.organization.slug, link ] }
    assert_equal %w[commonwealth-fusion-systems eni google], links.keys.sort
    assert links["google"].offtakes_from?
    assert links["eni"].offtakes_from?
    assert_match "more than $1 billion", links["eni"].evidence.sole.quote
    assert_match "leasing rights", links["commonwealth-fusion-systems"].description
  end

  test "ENTRA1's 2023 SEC quotes come off after the seed attaches its own sources" do
    load_seeds
    load Rails.root.join("db/data/20261022200000_entra1_drop_sec_evidence.rb")
    company = Organization.find_by!(slug: "entra1-energy")
    sec = Source.find_or_create_by!(url: Entra1DropSecEvidence::SOURCE_URL) { |source| source.source_kind = "web_page" }
    role = company.organization_roles.first
    [ company, role ].each { |fact| Evidence.create!(subject: fact, source: sec, quote: "ENTRA1 is a company from the filing", confidence: 0.9, found_by: "human") }

    Entra1DropSecEvidence.new(reason: "test").up

    assert_empty Evidence.where(source: sec, subject: [ company, role ])
    assert company.evidence.any?, "the company keeps its own site's quote"
    assert role.evidence.any?, "the role keeps its own site's quote"
    assert_nothing_raised { Entra1DropSecEvidence.new(reason: "test").up }
  end

  test "a role-only company seed leaves the company's other fields as they are, now and on a re-seed" do
    load_seeds
    slugs = %w[radiation-monitoring-devices faraday-technology x-wave-innovations ares-security operant-networks]
    slugs.each do |slug|
      Organization.find_by!(slug:).update_columns(country_code: "US", website: "https://example.org/#{slug}", legal_name: "#{slug} Inc.",
        hq_city: "Springfield", hq_state: "IL", description: "Added later by hand")
    end

    2.times { load_seeds }

    slugs.each do |slug|
      company = Organization.find_by!(slug:)
      assert_equal [ "US", "https://example.org/#{slug}", "#{slug} Inc.", "Springfield", "IL", "Added later by hand" ],
        company.attributes.values_at("country_code", "website", "legal_name", "hq_city", "hq_state", "description"), slug
    end
  end

  test "Indian Point's units from two companies' files share one site" do
    load_seeds

    units = Facility.where(name: [ "Indian Point 2", "Indian Point 3" ])
    assert_equal 2, units.count
    assert_equal 1, units.pluck(:parent_id).uniq.size
    assert_equal "Indian Point", units.first.parent.name
    assert_equal [ "Holtec Decommissioning International", "Holtec International" ],
      FacilityRelationship.where(facility: units).includes(:organization).map { |link| link.organization.name }.uniq.sort
  end

  test "ENTRA1's SEC cleanup fails loudly when a removal is refused, so it isn't recorded as applied" do
    load_seeds
    load Rails.root.join("db/data/20261022200000_entra1_drop_sec_evidence.rb")
    company = Organization.find_by!(slug: "entra1-energy")
    sec = Source.find_or_create_by!(url: Entra1DropSecEvidence::SOURCE_URL) { |source| source.source_kind = "web_page" }
    Evidence.where(subject: company).delete_all
    Evidence.create!(subject: company, source: sec, quote: "ENTRA1 is a company from the filing", confidence: 0.9, found_by: "human")

    assert_raises(RuntimeError) { Entra1DropSecEvidence.new(reason: "test").up }
    assert Evidence.where(subject: company, source: sec).exists?, "the only quote stays"
  end

  test "the TVA-ENTRA1 framework stays pending, outside ENTRA1's deals, after loading and reloading" do
    load_seeds
    tva = Organization.find_by!(slug: "tennessee-valley-authority")
    entra1 = Organization.find_by!(slug: "entra1-energy")
    link = Relationship.find_by!(from_organization_id: tva.id, to_organization_id: entra1.id, relationship_type: "offtake_with")
    assert link.pending?

    2.times { load_seeds }
    assert link.reload.pending?
    refute_includes CompanyProfile.new(entra1.reload).deals.map(&:id), link.id
  end

  test "Columbia is one site with its unit under it, carrying EIA's plant ID, and GE's reactors link to GE Vernova" do
    load_seeds

    site = Facility.find_by!(eia_plant_id: "371")
    assert_nil site.parent_id
    assert_equal 1, Facility.where(parent_id: site.id).count
    assert_equal 1, Facility.where(name: "Columbia Generating Station", parent_id: nil).count

    vendor = Organization.find_by!(slug: "ge-vernova")
    [ "Browns Ferry 1", "Browns Ferry 2", "Browns Ferry 3", "Brunswick 1" ].each do |unit|
      plant = Facility.find_by!(name: unit)
      assert plant.parent_id, "#{unit} sits under its site"
      assert FacilityRelationship.verified.exists?(organization: vendor, facility: plant, relationship_type: "vendor_for"), unit
    end
    assert_equal "H3D", Organization.find_by!(slug: "h3d").name

    # Urenco operates the Eunice plant once: through the site, not also
    # through its NRC unit (LES), which listed the plant twice (#957).
    eunice = Facility.find_by!(name: "Urenco USA enrichment facility")
    urenco = Organization.find_by!(slug: "urenco")
    assert_equal [ eunice.id ], urenco.facility_relationships.operates.pluck(:facility_id)
    assert_nil Facility.find_by(name: "Louisiana Energy Services (LES)"), "the seed doesn't make the NRC unit; the crawl and a person do"
  end

  test "is safe to re-run" do
    load_seeds
    Role.find_by!(key: "fuel").update!(name: "Edited")

    assert_no_difference(COUNTED) { load_seeds }
    assert_equal "Fuel", Role.find_by!(key: "fuel").name
  end
end
