require "test_helper"

class Seed::OrganizationLoaderTest < ActiveSupport::TestCase
  setup do
    Role.create!(key: "fuel", name: "Fuel")
    Role.create!(key: "enrichment", name: "Enrichment", parent: Role.find_by!(key: "fuel"))
    @dir = Dir.mktmpdir
  end

  teardown do
    FileUtils.remove_entry(@dir)
    FileUtils.remove_entry(@facilities_dir) if @facilities_dir
  end

  # Kept out of @dir, which holds only organization files.
  def facilities_file = File.join(@facilities_dir ||= Dir.mktmpdir, "facilities.yml")

  def write_file(slug, doc)
    File.write(File.join(@dir, "#{slug}.yml"), doc.deep_stringify_keys.to_yaml)
  end

  def org(name, website:, **extra)
    { name: name, aliases: [], website: website, hq: nil, country_code: "US", status: "active",
      roles: [], technologies: [], relationships: [], facilities: [], notes: "" }.merge(extra)
  end

  def item(**extra)
    { source_url: "https://example.com/news", quote: "A quote.", confidence: 0.8, published: "2026-01-02" }.merge(extra)
  end

  test "tags a role and its sub-role, and records the source" do
    write_file("acme-fuel", org("Acme Fuel, Inc.", website: "https://acmefuel.com",
      roles: [ item(key: "fuel", subtype: "enrichment") ]))

    loader = Seed::OrganizationLoader.new(@dir).load!

    acme = Organization.find_by!(slug: "acme-fuel")
    assert_equal %w[enrichment fuel], acme.roles.pluck(:key).sort
    assert_equal({ created: 2, changed: 0, unchanged: 0 }, loader.results[:organization_role])
    assert_equal Date.new(2026, 1, 2), Source.find_by!(url: "https://example.com/news").published_on
  end

  test "a file that states no field leaves it; a null description leaves it too (#947); a source-only description leaves the text" do
    write_file("acme-fuel", org("Acme Fuel, Inc.", website: "https://acmefuel.com", description: { text: "By hand", source_url: "https://example.com/a", quote: "By hand" }))
    Seed::OrganizationLoader.new(@dir).load!
    acme = Organization.find_by!(slug: "acme-fuel")
    acme.update_columns(hq_city: "Springfield", legal_name: "Acme Fuel, Inc.")

    sparse = { name: "Acme Fuel, Inc.", status: "active", roles: [], technologies: [], relationships: [], facilities: [], notes: "" }
    write_file("acme-fuel", sparse)
    Seed::OrganizationLoader.new(@dir).load!
    assert_equal [ "https://acmefuel.com", "US", "By hand", "Springfield", "Acme Fuel, Inc." ],
      acme.reload.attributes.values_at("website", "country_code", "description", "hq_city", "legal_name")

    write_file("acme-fuel", sparse.merge(description: { source_url: "https://example.com/a", quote: "By hand" }))
    Seed::OrganizationLoader.new(@dir).load!
    assert_equal "By hand", acme.reload.description

    write_file("acme-fuel", sparse.merge(description: nil))
    Seed::OrganizationLoader.new(@dir).load!
    assert_equal "By hand", acme.reload.description, "null is not stated, never clear it (#947)"
  end

  # #947: the 25 Nov seed run cleared HQs and a website Tosin had approved that day, from files that said null.
  test "null or blank in a file never clears a value" do
    write_file("acme-fuel", org("Acme Fuel, Inc.", website: "https://acmefuel.com", hq: { city: "Natick", state: "MA" },
      short_description: { text: "Fuel maker", source_url: "https://example.com/a", quote: "Fuel maker" }))
    Seed::OrganizationLoader.new(@dir).load!
    acme = Organization.find_by!(slug: "acme-fuel")

    [ { website: nil, hq: nil, short_description: nil, legal_name: nil, country_code: nil },
      { website: "", hq: { city: "", state: "" }, short_description: { text: "" }, legal_name: "", country_code: "" } ].each do |blanks|
      write_file("acme-fuel", org("Acme Fuel, Inc.", website: nil, **blanks))
      Seed::OrganizationLoader.new(@dir).load!
      assert_equal [ "https://acmefuel.com", "Natick", "MA", "Fuel maker", "US" ],
        acme.reload.attributes.values_at("website", "hq_city", "hq_state", "short_description", "country_code"), blanks.inspect
    end
  end

  def approve(record, **values)
    result = Directory::FactWriter.write(record.class.name.underscore.to_sym, values.merge(id: record.id),
      verification: { status: "verified", by: "human:tosin", reason: "Approved in Today", context: { "candidate_id" => 1 } })
    assert result.ok?, result.errors.inspect
  end

  test "a value a person approved after the seed wrote it stands; the file's other values still load (#947)" do
    write_file("acme-fuel", org("Acme Fuel, Inc.", website: "https://acmefuel.com", hq: { city: "Lakewood", state: "CO" },
      description: { text: "Old text", source_url: "https://example.com/a", quote: "Old text" }))
    Seed::OrganizationLoader.new(@dir).load!
    acme = Organization.find_by!(slug: "acme-fuel")
    approve(acme, hq_city: "Denver", website: "https://acme.example")

    write_file("acme-fuel", org("Acme Fuel, Inc.", website: "https://acmefuel.com", hq: { city: "Lakewood", state: "CO" },
      description: { text: "New text", source_url: "https://example.com/a", quote: "New text" }))
    loader = Seed::OrganizationLoader.new(@dir).load!
    acme.reload
    assert_equal [ "Denver", "CO", "https://acme.example" ], acme.attributes.values_at("hq_city", "hq_state", "website"), "approved: kept"
    assert_equal "New text", acme.description, "not decided by a person since: the file's value loads"
    assert_equal 2, loader.kept.size
    assert_match(/acme-fuel: kept organization #{acme.id}'s hq_city "Denver", approved after the seed wrote it; the file says "Lakewood"/, loader.kept.join("\n"))

    again = Seed::OrganizationLoader.new(@dir).load!
    assert_equal "Denver", acme.reload.hq_city, "still kept on every later run"
    assert_equal 0, again.results[:organization][:changed]

    write_file("acme-fuel", org("Acme Fuel, Inc.", website: "https://acme.example", hq: { city: "Denver", state: "CO" },
      description: { text: "New text", source_url: "https://example.com/a", quote: "New text" }))
    assert_empty Seed::OrganizationLoader.new(@dir).load!.kept, "a file brought into line keeps nothing"
  end

  test "a company a person renamed keeps its name; the file's old name still finds it (#967)" do
    [ "https://acmefuel.com", nil ].each do |website|
      Organization.where("name ILIKE 'Acme%'").destroy_all
      doc = org("Acme Fuel", website:, description: { text: "Makes fuel.", source_url: "https://example.com/a", quote: "Acme makes fuel." })
      write_file("acme-fuel", doc)
      Seed::OrganizationLoader.new(@dir).load!
      acme = Organization.find_by!(name: "Acme Fuel")
      result = DataQuality::Review.approve_fact(type: "Organization", id: acme.id, by: "human:tosin", attributes: { name: "Acme Nuclear" })
      assert result.ok?, result.errors.inspect

      loader = Seed::OrganizationLoader.new(@dir).load!

      assert_equal "Acme Nuclear", acme.reload.name, "website #{website.inspect}"
      assert_equal 1, Organization.where("name ILIKE 'Acme%'").count, "no second company"
      assert_match(/acme-fuel: kept organization #{acme.id}'s name "Acme Nuclear", approved after the seed wrote it; the file says "Acme Fuel"/, loader.kept.join("\n"))
      assert_equal 0, Seed::OrganizationLoader.new(@dir).load!.results[:organization][:changed], "every later run keeps it"

      write_file("acme-fuel", doc.merge(name: "Acme Nuclear"))
      assert_empty Seed::OrganizationLoader.new(@dir).load!.kept, "a file brought into line keeps nothing"
    end
  end

  test "a company an agent renamed takes the file's name back (#967)" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com"))
    Seed::OrganizationLoader.new(@dir).load!
    acme = Organization.find_by!(name: "Acme Fuel")
    Directory::FactWriter.write(:organization, { id: acme.id, name: "Acme Fuel Co" }, verification: { status: "verified", by: "agent:crawler" })

    assert_empty Seed::OrganizationLoader.new(@dir).load!.kept
    assert_equal "Acme Fuel", acme.reload.name
  end

  test "a site a person renamed back to one of the file's former names isn't renamed again (#967)" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", facilities: [ item(name: "Acme Station", type: "owns"),
      item(name: "Acme Station 1", site: "Acme Station", type: "operates") ]))
    details = { "facilities" => [ { "name" => "Acme Station", "other_names" => [ "Acme Plant" ],
      "state" => { "value" => "TN", "source_url" => "https://example.com/where", "quote" => "In Tennessee." } } ] }
    File.write(facilities_file, details.to_yaml)
    Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load!
    site = Facility.find_by!(name: "Acme Station", parent_id: nil)
    result = DataQuality::Review.approve_fact(type: "Facility", id: site.id, by: "human:tosin", attributes: { name: "Acme Plant" })
    assert result.ok?, result.errors.inspect
    assert_equal "Acme Plant", site.reload.name

    loader = Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load!

    assert_equal [ "Acme Plant", "TN" ], site.reload.attributes.values_at("name", "state")
    assert_equal 1, Facility.where(parent_id: nil).where("name ILIKE 'Acme%'").count, "no second site"
    assert_match(/facilities.yml: kept facility #{site.id}'s name "Acme Plant"/, loader.kept.join("\n"))
    assert_equal [ site.id ], Facility.where(name: "Acme Station 1").pluck(:parent_id), "its unit stays under it, found by the file's name (Copilot)"
  end

  # A site a person renamed, with its unit and details, loaded again from facilities.yml.
  def renamed_site(person_name, file_name: "Acme Station", other_names: [ "Acme Plant" ])
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", facilities: [ item(name: "Acme Station", type: "owns"),
      item(name: "Acme Station 1", site: "Acme Station", type: "operates") ]))
    File.write(facilities_file, { "facilities" => [ { "name" => "Acme Station", "other_names" => [ "Acme Plant" ] } ] }.to_yaml)
    Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load!
    site = Facility.find_by!(name: "Acme Station", parent_id: nil)
    result = DataQuality::Review.approve_fact(type: "Facility", id: site.id, by: "human:tosin", attributes: { name: person_name })
    assert result.ok?, result.errors.inspect

    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", facilities: [ item(name: file_name, type: "owns"),
      item(name: "Acme Station 1", site: file_name, type: "operates") ],
      licensing: [ licensing(facility: file_name, nrc_docket: "50-9999") ]))
    details = { "facilities" => [ { "name" => file_name, "other_names" => other_names,
      "state" => { "value" => "TN", "source_url" => "https://example.com/where", "quote" => "In Tennessee." } } ] }
    File.write(facilities_file, details.to_yaml)
    site
  end

  def assert_one_site(site, name)
    assert_nothing_raised { Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load! }
    assert_equal [ name, "TN" ], site.reload.attributes.values_at("name", "state")
    assert_equal [ site.id ], Facility.where(parent_id: nil).where("name ILIKE 'Acme%'").pluck(:id), "no second site"
    assert_equal [ site.id ], Facility.where(name: "Acme Station 1").pluck(:parent_id), "its unit stays under it"
    assert_equal 2, site.facility_relationships.count + Facility.find_by!(name: "Acme Station 1").facility_relationships.count
    assert_equal site.id, LicensingStage.sole.facility_id, "a licensing stage naming it by the file's name finds it (Copilot)"
  end

  test "a site a person renamed keeps its name when the file brings in a new one; the load finds it by id (Copilot, #970)" do
    site = renamed_site("Acme Plant", file_name: "Acme Works", other_names: [ "Acme Station", "Acme Plant" ])
    assert_one_site(site, "Acme Plant")
  end

  test "a site a person renamed only in punctuation keeps its name; the file's spelling still finds it (Copilot, #970)" do
    site = renamed_site("Acme-Station", other_names: [])
    assert_one_site(site, "Acme-Station")
  end

  test "a site found under a former name only through a lookup is guarded from its record (Copilot, #970)" do
    site = Facility.create!(name: "Acme Plant", nrc_docket: "07000001")
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", facilities: [ item(name: "Acme Station", type: "owns") ]))
    File.write(facilities_file, { "facilities" => [ { "name" => "Acme Station", "other_names" => [ "Acme Plant" ] } ] }.to_yaml)
    approve(site, state: "NM")

    assert_nothing_raised { Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load! }
  end

  test "a hand edit in the admin stands too (Infra, #947)" do
    doc = org("Acme Fuel, Inc.", website: "https://acmefuel.com", hq: { city: "Lakewood", state: "CO", source_url: "https://example.com/a", quote: "Lakewood, CO" })
    write_file("acme-fuel", doc)
    Seed::OrganizationLoader.new(@dir).load!
    acme = Organization.find_by!(slug: "acme-fuel")
    result = DataQuality::Review.approve_fact(type: "Organization", id: acme.id, by: "human:tosin", attributes: { hq_city: "Denver" })
    assert result.ok?, result.errors.inspect
    assert_equal({ "by_hand" => true }, VerificationEvent.where(subject: acme).order(:id).last.context)

    loader = Seed::OrganizationLoader.new(@dir).load!
    assert_equal "Denver", acme.reload.hq_city
    assert_match(/kept organization #{acme.id}'s hq_city "Denver"/, loader.kept.join("\n"))
  end

  test "the seed's own writes have no context or reason; any other human change stands, an agent's doesn't (Database, #947)" do
    write_file("acme-fuel", org("Acme Fuel, Inc.", website: "https://acmefuel.com", hq: { city: "Lakewood", state: "CO" }))
    Seed::OrganizationLoader.new(@dir).load!
    acme = Organization.find_by!(slug: "acme-fuel")
    last = VerificationEvent.where(subject: acme).order(:id).last
    assert_equal [ {}, nil ], [ last.context, last.reason ]

    # A data-step correction: a human, a reason, no context.
    Directory::FactWriter.write(:organization, { id: acme.id, hq_city: "Golden" },
      verification: { status: "verified", by: "human:tosin", reason: "Fix HQ; deploy abc1234, PR #9" })
    Seed::OrganizationLoader.new(@dir).load!
    assert_equal "Golden", acme.reload.hq_city, "a data-step write stands"

    # The seed's hold: pending, with its reason and no context; not a person's decision (Database).
    Directory::FactWriter.write(:organization, { id: acme.id, hq_city: "Littleton" },
      verification: { status: "pending", by: "human:tosin", reason: "Needs a direct quote" })
    Seed::OrganizationLoader.new(@dir).load!
    assert_equal "Lakewood", acme.reload.hq_city, "the seed's hold is the seed's"
    acme.verify!(by: "human:tosin")
    Directory::FactWriter.write(:organization, { id: acme.id, hq_city: "Golden" },
      verification: { status: "verified", by: "human:tosin", reason: "Fix HQ; deploy abc1234, PR #9" })

    # The seed's write: a human, no context and no reason.
    Directory::FactWriter.write(:organization, { id: acme.id, hq_city: "Arvada" }, verification: { status: "verified", by: "human:tosin" })
    Seed::OrganizationLoader.new(@dir).load!
    assert_equal "Lakewood", acme.reload.hq_city, "the seed's own earlier write is the seed's to change"

    Directory::FactWriter.write(:organization, { id: acme.id, hq_city: "Aurora" }, verification: { status: "verified", by: "agent:verifier/x", reason: "Seen on the site" })
    Seed::OrganizationLoader.new(@dir).load!
    assert_equal "Lakewood", acme.reload.hq_city, "an agent's change isn't a person's decision"
  end

  # Copilot's review of #948.
  test "an approval decides the fields its claim stated, even unchanged; a seed putting back the approved value keeps it decided" do
    write_file("acme-fuel", org("Acme Fuel, Inc.", website: "https://acmefuel.com", hq: { city: "Denver", state: "CO" }))
    Seed::OrganizationLoader.new(@dir).load!
    acme = Organization.find_by!(slug: "acme-fuel")
    source = Source.create!(url: "https://acmefuel.com/contact", source_kind: "web_page")
    claim = Candidate.create!(source:, kind: "organization", payload: { "name" => "Acme Fuel, Inc.", "hq_city" => "Lakewood", "hq_state" => "CO" }, quote: "Lakewood, CO")
    assert Directory::FactWriter.write(:organization, { id: acme.id, hq_city: "Lakewood", hq_state: "CO" },
      verification: { status: "verified", by: "human:tosin", reason: "Approved in Today", context: { "candidate_id" => claim.id } }).ok?
    assert_not VerificationEvent.where(subject: acme).order(:id).last.changed_values.key?("hq_state"), "the state didn't change"

    # A file that moves the state: the approval decided it too, so it stays CO.
    write_file("acme-fuel", org("Acme Fuel, Inc.", website: "https://acmefuel.com", hq: { city: "Lakewood", state: "UT" }))
    loader = Seed::OrganizationLoader.new(@dir).load!
    assert_equal [ "Lakewood", "CO" ], acme.reload.attributes.values_at("hq_city", "hq_state")
    assert_match(/hq_state "CO".*the file says "UT"/, loader.kept.join("\n"))
    assert_equal "Acme Fuel, Inc.", acme.name, "a claim's name is identity, never decided"

    # An old seed run reverts the city, then the seed puts the approved city back: it's decided again.
    Directory::FactWriter.write(:organization, { id: acme.id, hq_city: nil }, verification: { status: "verified", by: "human:tosin" })
    Directory::FactWriter.write(:organization, { id: acme.id, hq_city: "Lakewood" }, verification: { status: "verified", by: "human:tosin" })
    write_file("acme-fuel", org("Acme Fuel, Inc.", website: "https://acmefuel.com", hq: { city: "Denver", state: "CO" }))
    Seed::OrganizationLoader.new(@dir).load!
    assert_equal "Lakewood", acme.reload.hq_city
  end

  test "the guard finds the company as the write does, not by its file's slug; a kept website can't lose the match" do
    write_file("acme-fuel", org("Acme Fuel, Inc.", website: "https://acmefuel.com"))
    Seed::OrganizationLoader.new(@dir).load!
    acme = Organization.find_by!(slug: "acme-fuel")
    approve(acme, website: "https://acme.example")

    FileUtils.rm(File.join(@dir, "acme-fuel.yml"))
    write_file("acme", org("Acme Fuel, Inc.", website: "https://acmefuel.com"))
    assert_no_difference "Organization.count" do
      Seed::OrganizationLoader.new(@dir).load!
    end
    assert_equal "https://acme.example", acme.reload.website
  end

  test "a number the file writes differently is the same value, never a false Kept (Database, #947)" do
    write_file("plant-co", org("Plant Co", website: "https://plantco.example"))
    loader = Seed::OrganizationLoader.new(@dir)
    assert loader.send(:same_value?, 50, BigDecimal("50.0"))
    assert loader.send(:same_value?, "50", 50.0)
    assert_not loader.send(:same_value?, 50, BigDecimal("50.5"))
    assert_not loader.send(:same_value?, "Denver", "Lakewood")
  end

  test "a relationship description a person approved stands; a null one never clears it (#947)" do
    write_file("microsoft", org("Microsoft", website: "https://microsoft.com"))
    link = item(to: "Microsoft", type: "supplies", description: "Signed fusion PPA (May 2023)")
    write_file("helion", org("Helion", website: "https://helionenergy.com", relationships: [ link ]))
    Seed::OrganizationLoader.new(@dir).load!
    relationship = Relationship.sole
    approve(relationship, description: "Fusion PPA for 50 MW from 2028")

    loader = Seed::OrganizationLoader.new(@dir).load!
    assert_equal "Fusion PPA for 50 MW from 2028", relationship.reload.description
    assert_equal 1, loader.kept.size

    write_file("helion", org("Helion", website: "https://helionenergy.com", relationships: [ link.merge(description: nil) ]))
    Seed::OrganizationLoader.new(@dir).load!
    assert_equal "Fusion PPA for 50 MW from 2028", relationship.reload.description
  end

  test "a re-seed counts what it changed apart from what it only restated (#301)" do
    write_file("acme-fuel", org("Acme Fuel, Inc.", website: "https://acmefuel.com", roles: [ item(key: "fuel") ]))
    Seed::OrganizationLoader.new(@dir).load!

    again = Seed::OrganizationLoader.new(@dir).load!
    assert_equal({ created: 0, changed: 0, unchanged: 1 }, again.results[:organization], "nothing new: unchanged, not updated")
    assert_equal({ created: 0, changed: 0, unchanged: 1 }, again.results[:organization_role])

    write_file("acme-fuel", org("Acme Fuel, Inc.", website: "https://acmefuel.org", roles: [ item(key: "fuel") ]))
    edited = Seed::OrganizationLoader.new(@dir).load!
    assert_equal 1, edited.results[:organization][:changed]
  end

  test "organizations sharing a website get no matching domain" do
    write_file("parent", org("Parent Co", website: "https://shared.com"))
    write_file("child", org("Child Co", website: "https://www.shared.com/child"))
    write_file("solo", org("Solo Co", website: "https://solo.com"))

    Seed::OrganizationLoader.new(@dir).load!

    assert_equal [ nil, nil ], Organization.where(slug: %w[parent child]).pluck(:domain)
    assert_equal "https://shared.com", Organization.find_by!(slug: "parent").website
    assert_equal "solo.com", Organization.find_by!(slug: "solo").domain
  end

  test "a later facility entry with blank details doesn't erase ones already stored" do
    write_file("a-owner", org("A Owner", website: "https://a-owner.com",
      facilities: [ item(name: "Plant Vogtle", type: "owns", city: "Waynesboro", state: "GA") ]))
    write_file("b-operator", org("B Operator", website: "https://b-operator.com",
      facilities: [ item(name: "Plant Vogtle", type: "operates", city: "", state: "  ") ]))

    Seed::OrganizationLoader.new(@dir).load!

    vogtle = Facility.find_by!(name: "Plant Vogtle")
    assert_equal [ "Waynesboro", "GA" ], [ vogtle.city, vogtle.state ]
    assert_equal 2, vogtle.facility_relationships.count
  end

  # #251: an owns-link listed twice with different sources, the first
  # without a share and the second with it, was rewriting the share on
  # every re-seed (nil, then back) and logging four verification events
  # each time. A missing ownership_pct is "nothing to say", not "clear".
  test "a second entry about the same owns-link that omits the share keeps the one another entry set" do
    write_file("a-owner", org("A Owner", website: "https://a-owner.com",
      facilities: [ item(name: "Plant Vogtle", type: "owns", ownership_pct: 45.7),
                    item(name: "Plant Vogtle", type: "owns", source_url: "https://example.com/other",
                      quote: "A Owner has a stake.") ])) # no ownership_pct

    Seed::OrganizationLoader.new(@dir).load!

    link = Facility.find_by!(name: "Plant Vogtle").facility_relationships.sole
    assert_equal 45.7, link.ownership_pct, "the first entry's share stands"
    first_events = link.verification_events.count

    # A re-seed logs no event, because the second entry doesn't clear the share.
    Seed::OrganizationLoader.new(@dir).load!

    assert_equal first_events, link.verification_events.count, "a re-seed logs nothing when nothing changed"
    assert_equal 45.7, link.reload.ownership_pct
  end

  test "loads brand names, descriptions, an HQ in two entries, and ownership stakes" do
    write_file("acme-fuel", org("Acme Fuel, Inc.", website: "https://acmefuel.com",
      legal_name: "Acme Fuel, Inc.",
      description: { "text" => "Makes fuel.", "source_url" => "https://example.com/about", "quote" => "Acme Fuel, Inc. makes fuel." },
      hq: [ { "state" => "TN" }, item(city: "Oak Ridge", source_url: "https://example.com/hq", quote: "Based in Oak Ridge.") ],
      facilities: [ item(name: "Acme Plant", type: "owns", ownership_pct: 40.0) ]))

    Seed::OrganizationLoader.new(@dir).load!

    acme = Organization.find_by!(slug: "acme-fuel")
    assert_equal [ "Acme Fuel, Inc.", "Makes fuel.", "Oak Ridge", "TN" ], [ acme.legal_name, acme.description, acme.hq_city, acme.hq_state ]
    assert_equal 2, acme.evidence.count, "the description and the sourced HQ entry"
    assert_equal 40, acme.facility_relationships.sole.ownership_pct
  end

  test "each record quote says which fields it backs (#398)" do
    write_file("acme-fuel", org("Acme Fuel, Inc.", website: "https://acmefuel.com",
      legal_name: "Acme Fuel, Inc.",
      description: { "text" => "Makes fuel.", "source_url" => "https://example.com/about", "quote" => "Acme Fuel, Inc. makes fuel." },
      hq: [ { "state" => "TN" }, item(city: "Oak Ridge", source_url: "https://example.com/hq", quote: "Based in Oak Ridge.") ]))

    Seed::OrganizationLoader.new(@dir).load!
    Seed::OrganizationLoader.new(@dir).load!

    fields = Organization.find_by!(slug: "acme-fuel").evidence.to_h { |row| [ row.quote, row.fields ] }
    assert_equal({ "Acme Fuel, Inc. makes fuel." => %w[description legal_name], "Based in Oak Ridge." => %w[hq_city] }, fields,
      "the description's quote also states the legal name; the HQ entry gives only the city; a re-seed changes nothing")
  end

  test "a company file marked pending leaves the company for Tosin's Create; its roles are added, and his Create publishes it" do
    role = item(key: "fuel", source_url: "https://example.com/role", quote: "Acme Fuel supplies fuel.")
    about = { "text" => "Makes fuel.", "source_url" => "https://example.com/about", "quote" => "Acme Fuel makes fuel." }
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", pending: true, description: about, roles: [ role ]))
    existing = Organization.create!(name: "Waiting Co", slug: "waiting-co", verification_status: "pending")
    existing.aliases.create!(alias: "Waiting Co") # its name, as FactWriter stores it
    write_file("waiting-co", org("Waiting Co", website: "https://waiting.example.com", pending: true, roles: [ role ]))

    Seed::OrganizationLoader.new(@dir).load!

    acme = Organization.find_by!(slug: "acme-fuel")
    assert acme.pending?, "created pending, not published"
    assert existing.reload.pending?, "an existing pending company isn't verified by the seed"
    assert_equal 1, acme.organization_roles.count, "its roles are still added"

    # Tosin's Create in Today: the company's own quote lets it publish.
    result = DataQuality::Review.approve_fact(type: "Organization", id: acme.id, by: "human:tosin", reason: "Created in Today")
    assert result.ok?, Array(result.errors).inspect
    Seed::OrganizationLoader.new(@dir).load!
    assert acme.reload.verified?, "a re-seed never undoes his decision"
  end

  test "a pending company a person rejected or took off since is left as decided; the seed still loads" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", pending: true,
      roles: [ item(key: "fuel", source_url: "https://example.com/role", quote: "Acme Fuel supplies fuel.") ]))
    Seed::OrganizationLoader.new(@dir).load!
    acme = Organization.find_by!(slug: "acme-fuel")

    acme.reject!(by: "human:tosin")
    assert_nothing_raised { Seed::OrganizationLoader.new(@dir).load! }
    assert acme.reload.rejected?

    acme.update_columns(verification_status: "unpublished")
    assert_nothing_raised { Seed::OrganizationLoader.new(@dir).load! }
    assert acme.reload.unpublished?
  end

  test "a pending company file never adds an unquoted legal name as an alias" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", pending: true, legal_name: "Acme Fuel Holdings, Inc.",
      aliases: [ "Acme Fuel Holdings, Inc.", "Acme" ]))

    Seed::OrganizationLoader.new(@dir).load!

    acme = Organization.find_by!(slug: "acme-fuel")
    assert_nil acme.legal_name
    assert_equal [ "Acme", "Acme Fuel" ], acme.aliases.pluck(:alias).sort
  end

  test "a description with no text cites the company itself, not a description field" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com",
      description: { "source_url" => "https://acmefuel.com", "quote" => "Acme Fuel - Home" }))

    Seed::OrganizationLoader.new(@dir).load!

    acme = Organization.find_by!(slug: "acme-fuel")
    assert_nil acme.description
    assert_equal [ [ "Acme Fuel - Home", nil ] ], acme.evidence.map { |row| [ row.quote, row.fields ] }
  end

  test "website_quote cites the company's website" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com",
      website_quote: { "source_url" => "https://acmefuel.com", "quote" => "Acme Fuel | Home" }))

    Seed::OrganizationLoader.new(@dir).load!

    acme = Organization.find_by!(slug: "acme-fuel")
    assert_equal "https://acmefuel.com", acme.website
    assert_equal [ [ "Acme Fuel | Home", [ "website" ] ] ], acme.evidence.map { |row| [ row.quote, row.fields ] }
  end

  test "a legal name is cited by the quote that states it" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", legal_name: "Acme Fuel, Inc.",
      roles: [ item(key: "fuel", source_url: "https://example.com/role", quote: "Acme Fuel, Inc. supplies fuel.") ]))

    Seed::OrganizationLoader.new(@dir).load!

    acme = Organization.find_by!(slug: "acme-fuel")
    assert_equal "Acme Fuel, Inc.", acme.legal_name
    assert_equal [ "Acme Fuel, Inc. supplies fuel." ], acme.evidence.map(&:quote)
  end

  test "a legal name no quote states is left blank" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", legal_name: "Acme Fuel Holdings, Inc.",
      aliases: [ "Acme", "Acme Fuel Holdings, Inc." ],
      description: { "text" => "Makes fuel.", "source_url" => "https://example.com/about", "quote" => "We make fuel." }))

    Seed::OrganizationLoader.new(@dir).load!

    acme = Organization.find_by!(slug: "acme-fuel")
    assert_nil acme.legal_name
    assert_equal [ "Acme" ], acme.aliases.map(&:alias) - [ "Acme Fuel" ], "nor is it an alias"
  end

  test "a description's other quotes back the rest of its text" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com",
      description: { "text" => "Makes fuel and vanadium.", "source_url" => "https://example.com/about", "quote" => "We make fuel.",
        "also" => [ { "quote" => "We also make vanadium." },
          { "quote" => "Acme's vanadium plant opened.", "source_url" => "https://example.com/news" } ] }))

    Seed::OrganizationLoader.new(@dir).load!

    evidence = Organization.find_by!(slug: "acme-fuel").evidence.includes(:source)
    assert_equal [ [ "We make fuel.", "https://example.com/about" ], [ "We also make vanadium.", "https://example.com/about" ],
      [ "Acme's vanadium plant opened.", "https://example.com/news" ] ].sort, evidence.map { |e| [ e.quote, e.source.url ] }.sort
  end

  test "facilities.yml details are written field by field, each with its own quote" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", facilities: [ item(name: "Acme Plant", type: "owns") ]))
    File.write(facilities_file, { "facilities" => [ {
      "name" => "Acme Plant",
      "status" => { "value" => "operating", "source_url" => "https://example.com/status", "quote" => "Running since 2020." },
      "city" => { "value" => nil, "source_url" => "https://example.com/where", "quote" => "Near Sometown." }
    } ] }.to_yaml)

    Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load!

    plant = Facility.find_by!(name: "Acme Plant")
    assert plant.operating?
    assert_nil plant.city, "a blank value isn't written"
    assert_includes plant.evidence.pluck(:quote), "Running since 2020."
  end

  test "a plant value a person approved after the seed wrote it stands, in facilities.yml and in a company's file (#960)" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", facilities: [ item(name: "Acme Plant", type: "owns", status: "planned", state: "TN") ]))
    details = { "facilities" => [ {
      "name" => "Acme Plant",
      "city" => { "value" => "Oak Ridge", "source_url" => "https://example.com/where", "quote" => "In Oak Ridge." },
      "thermal_power_kw" => { "value" => 100, "source_url" => "https://example.com/power", "quote" => "100 kWt." }
    } ] }
    File.write(facilities_file, details.to_yaml)
    Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load!
    plant = Facility.find_by!(name: "Acme Plant")
    approve(plant, city: "Kingston", thermal_power_kw: 250, status: "under_construction")

    loader = Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load!

    plant.reload
    assert_equal [ "Kingston", 250, "under_construction", "TN" ], plant.attributes.values_at("city", "thermal_power_kw", "status", "state")
    kept = loader.kept.join("\n")
    assert_match(/facilities.yml: kept facility #{plant.id}'s city "Kingston", approved after the seed wrote it; the file says "Oak Ridge"/, kept)
    assert_match(/facilities.yml: kept facility #{plant.id}'s thermal_power_kw 250/, kept)
    assert_match(/acme-fuel: kept facility #{plant.id}'s status "under_construction"/, kept)
    assert_not plant.evidence.where(quote: "100 kWt.").where("created_at > ?", 1.minute.ago).count > 1, "no second citation for the file's power"
    assert_equal 0, Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load!.results.dig(:facility, :changed).to_i, "still kept on every later run"
  end

  test "a plant's EIA ID and short name a person approved after the seed wrote them stand (Data Quality, #963)" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", facilities: [ item(name: "Acme Plant", type: "owns") ]))
    File.write(facilities_file, { "facilities" => [ { "name" => "Acme Plant", "eia_plant_id" => "649", "short_name" => "Acme" } ] }.to_yaml)
    Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load!
    plant = Facility.find_by!(name: "Acme Plant")
    approve(plant, eia_plant_id: "650", short_name: "Acme 1")

    loader = Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load!

    assert_equal [ "650", "Acme 1" ], plant.reload.attributes.values_at("eia_plant_id", "short_name")
    kept = loader.kept.join("\n")
    assert_match(/facilities.yml: kept facility #{plant.id}'s eia_plant_id "650", approved after the seed wrote it; the file says "649"/, kept)
    assert_match(/facilities.yml: kept facility #{plant.id}'s short_name "Acme 1"/, kept)

    File.write(facilities_file, { "facilities" => [ { "name" => "Acme Plant", "eia_plant_id" => "650", "short_name" => "Acme 1" } ] }.to_yaml)
    assert_empty Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load!.kept, "a file in line with the approval keeps nothing"
  end

  test "facilities.yml details for a plant found only by an alias are written, and guarded (#963)" do
    plant = Facility.create!(name: "Acme Plant", state: "TN")
    plant.aliases.create!(alias: "Acme Station")
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", facilities: [ item(name: "Acme Station", type: "owns") ]))
    File.write(facilities_file, { "facilities" => [ { "name" => "Acme Station",
      "city" => { "value" => "Oak Ridge", "source_url" => "https://example.com/where", "quote" => "In Oak Ridge." } } ] }.to_yaml)

    Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load!
    assert_equal [ "Acme Plant", "Oak Ridge" ], plant.reload.attributes.values_at("name", "city")

    approve(plant, city: "Kingston")
    loader = Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load!
    assert_equal "Kingston", plant.reload.city
    assert_match(/facilities.yml: kept facility #{plant.id}'s city "Kingston"/, loader.kept.join("\n"))
  end

  test "a plant found by an alias keeps its name when a kept field pins the write to its id (Copilot, #963)" do
    plant = Facility.create!(name: "Acme Plant", status: "planned")
    plant.aliases.create!(alias: "Acme Station")
    approve(plant, status: "under_construction")
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com",
      facilities: [ item(name: "Acme Station", type: "owns", status: "planned", state: "TN") ]))

    Seed::OrganizationLoader.new(@dir).load!

    plant.reload
    assert_equal [ "Acme Plant", "under_construction", "TN" ], plant.attributes.values_at("name", "status", "state")
    assert_equal 1, Facility.where(name: [ "Acme Plant", "Acme Station" ]).count, "no second plant"
  end

  test "a unit value a person approved after the seed wrote it stands; the unit's other values still load (#960)" do
    write_file("holtec", org("Holtec International", website: "https://holtec.com",
      facilities: [ item(name: "Indian Point 2", site: "Indian Point", type: "owns", status: "operating", state: "NY") ]))
    Seed::OrganizationLoader.new(@dir).load!
    unit = Facility.find_by!(name: "Indian Point 2")
    approve(unit, status: "shut_down")

    write_file("holtec", org("Holtec International", website: "https://holtec.com",
      facilities: [ item(name: "Indian Point 2", site: "Indian Point", type: "owns", status: "operating", state: "NY", city: "Buchanan") ]))
    loader = Seed::OrganizationLoader.new(@dir).load!

    unit.reload
    assert_equal [ "shut_down", "Buchanan" ], unit.attributes.values_at("status", "city")
    assert_equal unit.parent_id, Facility.find_by!(name: "Indian Point", parent_id: nil).id
    assert_match(/holtec: kept facility #{unit.id}'s status "shut_down"/, loader.kept.join("\n"))
  end

  test "facilities.yml thermal_power_kw (#721) is written with its quote, marked as stating that field" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", facilities: [ item(name: "Acme Plant", type: "owns") ]))
    File.write(facilities_file, { "facilities" => [ {
      "name" => "Acme Plant",
      "thermal_power_kw" => { "value" => 0.005, "source_url" => "https://example.com/licence", "quote" => "Licensed at 5 watts thermal." }
    } ] }.to_yaml)

    Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load!

    plant = Facility.find_by!(name: "Acme Plant")
    assert_equal BigDecimal("0.005"), plant.thermal_power_kw
    assert_equal [ "thermal_power_kw" ], plant.evidence.find_by!(quote: "Licensed at 5 watts thermal.").fields
  end

  test "facilities.yml thermal_power_kw without its page or quote fails the load" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", facilities: [ item(name: "Acme Plant", type: "owns") ]))
    File.write(facilities_file, { "facilities" => [ { "name" => "Acme Plant", "thermal_power_kw" => { "value" => 250 } } ] }.to_yaml)
    error = assert_raises(Seed::OrganizationLoader::Error) { Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load! }
    assert_match "thermal_power_kw needs a source_url and a quote", error.message
  end

  test "a plant written field by field counts once: created, then unchanged, then changed (#301)" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", facilities: [ item(name: "Acme Plant", type: "owns") ]))
    details = ->(status) do
      File.write(facilities_file, { "facilities" => [ {
        "name" => "Acme Plant",
        "status" => { "value" => status, "source_url" => "https://example.com/status", "quote" => "It is #{status}." },
        "state" => { "value" => "GA", "source_url" => "https://example.com/where", "quote" => "In Georgia." }
      } ] }.to_yaml)
    end
    load = -> { Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load!.results[:facility] }

    details.("operating")
    assert_equal({ created: 1, changed: 0, unchanged: 0 }, load.call)
    assert_equal({ created: 0, changed: 0, unchanged: 1 }, load.call, "restated: one unchanged row, not one per field")
    details.("planned")
    assert_equal({ created: 0, changed: 1, unchanged: 0 }, load.call, "edited: changed, not also unchanged")
  end

  test "a quote cited twice with different confidences takes the higher, so a re-seed changes nothing (#326)" do
    quote = { "source_url" => "https://example.com/plant", "quote" => "Acme Plant is a fusion plant." }
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com",
      facilities: [ item(name: "Acme Plant", type: "owns").merge(quote, "confidence" => 0.8) ]))
    File.write(facilities_file, { "facilities" => [ {
      "name" => "Acme Plant", "facility_type" => quote.merge("value" => "fusion_facility", "confidence" => 1.0)
    } ] }.to_yaml)
    load = -> { Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load!.results[:facility] }

    load.call
    plant = Facility.find_by!(name: "Acme Plant")
    assert_equal [ 1.0 ], plant.evidence.where(quote: quote["quote"]).pluck(:confidence).map(&:to_f)
    assert_equal({ created: 0, changed: 0, unchanged: 1 }, load.call, "nothing moves on a re-seed")
  end

  test "a bad confidence still fails the load, even beside a good one for the same quote (#353)" do
    quote = { "source_url" => "https://example.com/plant", "quote" => "Acme Plant is a fusion plant." }
    [ -0.2, "unknown", 1.5 ].each do |bad|
      write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com",
        facilities: [ item(name: "Acme Plant", type: "owns").merge(quote, "confidence" => bad) ]))
      File.write(facilities_file, { "facilities" => [ {
        "name" => "Acme Plant", "facility_type" => quote.merge("value" => "fusion_facility", "confidence" => 0.8)
      } ] }.to_yaml)

      error = assert_raises(Seed::OrganizationLoader::Error) { Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load! }
      assert_match "confidence #{bad.inspect} isn't a number from 0 to 1", error.message
      assert_nil Facility.find_by(name: "Acme Plant"), "nothing was written"
    end
  end

  test "terms added under a pending plant link approved since are verified with it, though the YAML still says pending" do
    entry = item(name: "Acme Plant", type: "offtakes_from", pending: true, pending_reason: "quote doesn't say it")
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", facilities: [ entry ]))
    Seed::OrganizationLoader.new(@dir).load!
    link = FacilityRelationship.sole

    travel 1.hour do
      link.verify!(by: "human:tosin")
      terms = [ { key: "acme-plant-ppa", agreement: "ppa", status: "signed", capacity_mw: 100 } ]
      write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", facilities: [ entry.merge(terms:) ]))
      Seed::OrganizationLoader.new(@dir).load!
    end

    assert DealTerm.find_by!(external_id: "acme-plant-ppa").verified?
    assert_equal [ "acme-plant-ppa" ], Directory::DealList.offtakes.map(&:key)
  end

  test "a plant link marked pending is created pending, and a rerun keeps a later decision" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com",
      facilities: [ item(name: "Acme Plant", type: "owns", pending: true, pending_reason: "quote doesn't say owns") ]))

    Seed::OrganizationLoader.new(@dir).load!
    link = FacilityRelationship.sole
    assert link.pending?
    assert_equal 1, link.evidence.count
    assert Facility.find_by!(name: "Acme Plant").verified?, "only the link waits, not the plant"

    # Tosin approves it in the admin later on.
    travel 1.hour do
      link.verify!(by: "human:tosin")
      Seed::OrganizationLoader.new(@dir).load!
    end
    assert link.reload.verified?

    link.reject!(by: "human:tosin")
    assert_nothing_raised { Seed::OrganizationLoader.new(@dir).load! }
    assert link.reload.rejected?, "a rejection made in the admin survives a rerun"
  end

  test "a plant an earlier seed loaded under a former name is renamed, not created again" do
    old = Facility.create!(name: "Acme Plant (Oak Ridge, TN)")
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", facilities: [ item(name: "Acme Plant", type: "owns") ]))
    File.write(facilities_file, { "facilities" => [ { "name" => "Acme Plant", "other_names" => [ "Acme Plant (Oak Ridge, TN)" ] } ] }.to_yaml)

    Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load!

    assert_equal [ old.id ], Facility.where("name LIKE ?", "Acme Plant%").pluck(:id)
    assert_equal [ "Acme Plant", "acme-plant" ], [ old.reload.name, old.slug ], "the slug a fresh seed would give it"
    assert_equal 1, old.facility_relationships.count
    assert_equal [ "Acme Plant (Oak Ridge, TN)" ], old.aliases.pluck(:alias), "the former name is now an alias"
    assert_equal old.id, Directory::Lookup.facility(name: "Acme Plant (Oak Ridge, TN)").id
  end

  test "a verified site whose name only changes case and punctuation is renamed in place" do
    old = Facility.create!(name: "Acme A Plantworks", verification_status: "verified", verified_by: "human:tosin")
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", facilities: [ item(name: "Acme A. PlantWorks", type: "owns") ]))
    File.write(facilities_file, { "facilities" => [ { "name" => "Acme A. PlantWorks", "other_names" => [ "Acme A Plantworks" ] } ] }.to_yaml)

    Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load!
    Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load!

    assert_equal [ old.id ], Facility.where("LOWER(name) LIKE ?", "acme a%").pluck(:id), "renamed, not created again"
    assert_equal [ "Acme A. PlantWorks", "acme-a-plantworks", "verified" ], [ old.reload.name, old.slug, old.verification_status ]
    assert_equal 1, old.facility_relationships.count
    # The old spelling normalizes to the new name, so FactWriter doesn't keep
    # it as an alias (a plant's own name isn't stored as one).
    assert_empty old.aliases
    assert_equal old.id, Directory::Lookup.facility(name: "acme a. plantworks").id
  end

  test "a plant's EIA plant ID is loaded, so EIA's crawl finds the seed site (#229)" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", facilities: [ item(name: "Acme Plant", type: "owns") ]))
    File.write(facilities_file, { "facilities" => [ { "name" => "Acme Plant", "eia_plant_id" => "649" } ] }.to_yaml)

    Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load!

    plant = Facility.find_by!(name: "Acme Plant")
    assert_equal "649", plant.eia_plant_id
    assert_equal plant.id, Directory::Lookup.facility(eia_plant_id: "649").id
    assert_empty Seed::OrganizationLoader.new(@dir, facilities: facilities_file).collisions
  end

  test "the dry run reports an EIA plant ID a duplicate site still holds" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", facilities: [ item(name: "Acme Plant", type: "owns") ]))
    File.write(facilities_file, { "facilities" => [ { "name" => "Acme Plant", "eia_plant_id" => "649" } ] }.to_yaml)
    Facility.create!(name: "Acme", eia_plant_id: "649")

    assert_equal [ "facilities.yml: \"Acme Plant\"'s EIA plant ID 649 already belongs to Acme (acme); merge it in first" ],
      Seed::OrganizationLoader.new(@dir, facilities: facilities_file).collisions.map { |line| line.sub(/: bin.*/, "") }
  end

  test "the dry run compares the site the loader writes to, not names: a same-named other site still collides" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", facilities: [ item(name: "Acme Plant", type: "owns") ]))
    File.write(facilities_file, { "facilities" => [ { "name" => "Acme Plant", "eia_plant_id" => "649" } ] }.to_yaml)
    Facility.create!(name: "Acme Plant")
    Facility.create!(name: "Acme Plant", eia_plant_id: "649") # a later, same-named site the loader won't write to

    assert_equal 1, Seed::OrganizationLoader.new(@dir, facilities: facilities_file).collisions.size
  end

  test "a site still under a former name that holds the plant ID is the loader's own target, not a collision" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", facilities: [ item(name: "Acme Plant", type: "owns") ]))
    File.write(facilities_file, { "facilities" => [
      { "name" => "Acme Plant", "other_names" => [ "Acme Plant (Oak Ridge, TN)" ], "eia_plant_id" => "649" } ] }.to_yaml)
    Facility.create!(name: "Acme Plant (Oak Ridge, TN)", eia_plant_id: "649")

    assert_empty Seed::OrganizationLoader.new(@dir, facilities: facilities_file).collisions
  end

  test "the collision message names the site to merge into" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", facilities: [ item(name: "Acme Plant", type: "owns") ]))
    File.write(facilities_file, { "facilities" => [ { "name" => "Acme Plant", "eia_plant_id" => "649" } ] }.to_yaml)
    kept = Facility.create!(name: "Acme Plant")
    duplicate = Facility.create!(name: "Acme", eia_plant_id: "649")

    assert_match "directory:merge_facility[#{duplicate.id},#{kept.id}]", Seed::OrganizationLoader.new(@dir, facilities: facilities_file).collisions.sole
  end

  test "a former name that was an unquoted legal name is dropped from the aliases on a rerun" do
    Directory::FactWriter.write(:organization, { name: "Acme Fuel Holdings, Inc.", slug: "acme-fuel" })
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", legal_name: "Acme Fuel Holdings, Inc.",
      aliases: [ "Acme", "Acme Fuel Holdings, Inc." ]))

    Seed::OrganizationLoader.new(@dir).load!

    acme = Organization.find_by!(slug: "acme-fuel")
    assert_equal "Acme Fuel", acme.name, "found under its former name and renamed"
    assert_equal [ "Acme", "Acme Fuel" ], acme.aliases.pluck(:alias).sort
    assert_equal [ [ "Acme Fuel Holdings, Inc." ], [ "Acme", "Acme Fuel" ] ],
      acme.verification_events.order(:id).last.changed_values["aliases"]
  end

  test "a facilities.yml plant already in the database must still be in an organization file" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com"))
    Facility.create!(name: "Nowhere Plant")
    File.write(facilities_file, { "facilities" => [ { "name" => "Nowhere Plant" } ] }.to_yaml)

    error = assert_raises(Seed::OrganizationLoader::Error) { Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load! }
    assert_match "Nowhere Plant", error.message
  end

  test "an organization an earlier seed loaded on its own is merged in, not collided with" do
    # The earlier seed: Acme USA as its own company, with an alias and a plant.
    write_file("acme", org("Acme", website: "https://acme.com"))
    write_file("acme-usa", org("Acme USA", website: "https://acme.com/usa", aliases: [ "AUSA" ],
      facilities: [ item(name: "Acme Plant", type: "operates") ]))
    Seed::OrganizationLoader.new(@dir).load!
    old = Organization.find_by!(slug: "acme-usa")

    # The new seed: Acme USA is part of Acme.
    File.delete(File.join(@dir, "acme-usa.yml"))
    write_file("acme", org("Acme", website: "https://acme.com", merges: [ "Acme USA" ], aliases: [ "Acme USA", "AUSA" ],
      facilities: [ item(name: "Acme Plant", type: "operates") ]))
    assert_empty Seed::OrganizationLoader.new(@dir).collisions, "a merged name isn't a collision"
    merged = Seed::OrganizationLoader.new(@dir).load!
    assert_equal({ created: 0, changed: 2, unchanged: 0 }, merged.results[:organization], "both companies changed (#301)")
    assert_equal({ created: 0, changed: 1, unchanged: 0 }, merged.results[:facility_relationship], "the moved link changed, though restated")

    acme = Organization.find_by!(slug: "acme")
    assert old.reload.unpublished?
    assert_match "Merged into Acme", old.verification_events.order(:id).last.reason
    assert_equal "human:tosin", old.verified_by
    assert_equal acme.id, Directory::Lookup.organization(name: "Acme USA").id
    assert_equal [ "Acme Plant" ], acme.facility_relationships.map { |link| link.facility.name }
    assert_empty old.aliases

    again = Seed::OrganizationLoader.new(@dir).load!
    assert_equal 1, Organization.where(slug: "acme").count, "a second run has nothing to merge"
    assert_equal({ created: 0, changed: 0, unchanged: 1 }, again.results[:organization])
    assert_equal({ created: 0, changed: 0, unchanged: 1 }, again.results[:facility_relationship])
  end

  test "a merge counts the links it moved, not one that stays as it was decided (#301)" do
    write_file("acme", org("Acme", website: "https://acme.com"))
    write_file("acme-usa", org("Acme USA", website: "https://acme.com/usa",
      facilities: [ item(name: "Acme Plant", type: "operates"), item(name: "Other Plant", type: "owns") ]))
    Seed::OrganizationLoader.new(@dir).load!
    old = Organization.find_by!(slug: "acme-usa")
    old.facility_relationships.joins(:facility).find_by!(facilities: { name: "Other Plant" }).unpublish!(by: "human:tosin", reason: "Sold")

    File.delete(File.join(@dir, "acme-usa.yml"))
    write_file("acme", org("Acme", website: "https://acme.com", merges: [ "Acme USA" ], aliases: [ "Acme USA" ]))
    merged = Seed::OrganizationLoader.new(@dir).load!

    assert_equal({ created: 0, changed: 1, unchanged: 0 }, merged.results[:facility_relationship], "the taken-off link isn't counted")
  end

  test "the dry run lists a name another organization already has" do
    write_file("acme", org("Acme", website: "https://acme.com"))
    write_file("acme-usa", org("Acme USA", website: "https://acme.com/usa"))
    Seed::OrganizationLoader.new(@dir).load!
    File.delete(File.join(@dir, "acme-usa.yml"))
    write_file("acme", org("Acme", website: "https://acme.com", aliases: [ "Acme USA" ]))

    assert_equal [ "acme: \"Acme USA\" already belongs to Acme USA (acme-usa)" ], Seed::OrganizationLoader.new(@dir).collisions
    assert_raises(Seed::OrganizationLoader::Error) { Seed::OrganizationLoader.new(@dir).load! }
  end

  test "the dry run ignores a website several files share, as the load does" do
    Organization.create!(name: "Acme Holdings", slug: "acme-holdings", domain: "acme.com")
    write_file("acme", org("Acme", website: "https://acme.com"))
    write_file("acme-fuel", org("Acme Fuel", website: "https://acme.com"))

    assert_empty Seed::OrganizationLoader.new(@dir).collisions
  end

  test "a link an earlier seed published goes back to pending once when marked pending" do
    write_file("acme", org("Acme", website: "https://acme.com", facilities: [ item(name: "Acme Plant", type: "owns") ]))
    Seed::OrganizationLoader.new(@dir).load!
    link = FacilityRelationship.sole
    assert link.verified?

    write_file("acme", org("Acme", website: "https://acme.com",
      facilities: [ item(name: "Acme Plant", type: "owns", pending: true, pending_reason: "Needs a quote that Acme owns it.") ]))
    Seed::OrganizationLoader.new(@dir).load!
    assert link.reload.pending?
    assert_equal [ "human:tosin", "Needs a quote that Acme owns it." ], link.verification_events.order(:id).last.slice(:by, :reason).values

    travel 1.hour do
      link.verify!(by: "human:tosin", reason: "Direct quote found")
      Seed::OrganizationLoader.new(@dir).load!
    end
    assert link.reload.verified?, "a human's later decision isn't undone by a rerun"
  end

  test "a facilities.yml plant must be in an organization file" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com"))
    File.write(facilities_file, { "facilities" => [ { "name" => "Nowhere Plant" } ] }.to_yaml)

    error = assert_raises(Seed::OrganizationLoader::Error) do
      Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load!
    end
    assert_match "Nowhere Plant", error.message
  end

  test "a plant whose organization-file write failed is reported, not crashed on, by its details" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com",
      facilities: [ item(name: "Acme Plant", type: "owns", facility_type: "not_a_type") ]))
    File.write(facilities_file, { "facilities" => [ { "name" => "Acme Plant",
      "city" => { "value" => "Oak Ridge", "source_url" => "https://example.com/news", "quote" => "In Oak Ridge." } } ] }.to_yaml)

    error = assert_raises(Seed::OrganizationLoader::Error) do
      Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load!
    end
    assert_match "Acme Plant", error.message
  end

  test "a seed file citing a non-web URL fails the load and names it" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com",
      roles: [ item(key: "fuel", source_url: "javascript:alert(1)") ]))

    error = assert_raises(Seed::OrganizationLoader::Error) { Seed::OrganizationLoader.new(@dir).load! }
    assert_match 'source "javascript:alert(1)": Url must be an absolute http or https address', error.message
    assert_nil Organization.find_by(slug: "acme-fuel"), "nothing is written"
  end

  test "fails as a whole when any fact can't be written" do
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com",
      relationships: [ item(type: "supplies", to: "Nobody At All", description: "x") ]))

    error = assert_raises(Seed::OrganizationLoader::Error) { Seed::OrganizationLoader.new(@dir).load! }
    assert_match "unknown organization \"Nobody At All\"", error.message
    assert_nil Organization.find_by(slug: "acme-fuel"), "nothing is written"
    assert_equal 0, Source.where(url: "https://example.com/news").count
  end

  # A licensing stage (#379): the NRC stage a project has reached, with its
  # docket and date, from an NRC record.
  def licensing(**extra)
    { stage: "construction_permit", nrc_docket: "50-7513", effective_on: Date.new(2023, 12, 14),
      facility: "Hermes 1", source_url: "https://www.nrc.gov/reactors/operating/list-power-reactor-units.html",
      quote: "NRC issued a construction permit to Hermes 1." }.merge(extra)
  end

  test "a licensing stage is written on the unit that holds the docket, with its evidence" do
    write_file("acme", org("Acme", website: "https://acme.com",
      facilities: [ item(name: "Hermes 1", type: "owns") ], licensing: [ licensing ]))

    Seed::OrganizationLoader.new(@dir).load!

    stage = LicensingStage.sole
    assert_equal [ "construction_permit", "05007513", Date.new(2023, 12, 14) ],
      [ stage.stage, stage.nrc_docket, stage.effective_on ]
    assert_equal "Hermes 1", stage.facility.name
    assert_equal "human:tosin", stage.verified_by
    assert_equal "NRC issued a construction permit to Hermes 1.", stage.evidence.sole.quote
  end

  test "a design approval is written on the developer, with its design" do
    write_file("acme", org("Acme", website: "https://acme.com",
      licensing: [ licensing(stage: "design_approval", design_name: "US460", facility: nil) ]))

    Seed::OrganizationLoader.new(@dir).load!

    stage = LicensingStage.sole
    assert_equal [ "design_approval", "US460" ], [ stage.stage, stage.design_name ]
    assert_equal "Acme", stage.organization.name
  end

  test "a licensing stage finds its unit by docket before name" do
    Facility.create!(name: "Hermes 1", verification_status: "verified", verified_by: "human:tosin") # an older record of that name
    unit = Facility.create!(name: "Hermes Unit 1", nrc_docket: "05007513", verification_status: "verified", verified_by: "human:tosin")
    write_file("acme", org("Acme", website: "https://acme.com", licensing: [ licensing ]))

    Seed::OrganizationLoader.new(@dir).load!

    assert_equal unit, LicensingStage.sole.facility
  end

  test "a pending licensing entry is refused: nobody could review it in the admin yet" do
    lead = licensing(pending: true, source_url: "https://world-nuclear-news.org/articles/permit", quote: "A permit.")
    write_file("acme", org("Acme", website: "https://acme.com", facilities: [ item(name: "Hermes 1", type: "owns") ], licensing: [ lead ]))

    error = assert_raises(Seed::OrganizationLoader::Error) { Seed::OrganizationLoader.new(@dir).load! }
    assert_match "pending: isn't supported for licensing stages", error.message
    assert_equal 0, LicensingStage.count
  end

  test "seed:check reads a stored notice's title, as FactWriter does" do
    url = "https://public-inspection.federalregister.gov/2026-10073.pdf"
    Source.create!(url:, source_kind: "web_page", title: "Long Mott Energy, LLC; Nuclear Regulatory Commission notice")
    write_file("acme", org("Acme", website: "https://acme.com", facilities: [ item(name: "Hermes 1", type: "owns") ],
      licensing: [ licensing(source_url: url, quote: "The application was docketed.") ]))

    assert_empty Seed::OrganizationLoader.new(@dir).licensing_source_problems
  end

  test "a licensing stage found by name on a unit with another docket fails the load" do
    Facility.create!(name: "Hermes 1", nrc_docket: "05007513", verification_status: "verified", verified_by: "human:tosin")
    write_file("acme", org("Acme", website: "https://acme.com", licensing: [ licensing(nrc_docket: "50-7514") ]))

    error = assert_raises(Seed::OrganizationLoader::Error) { Seed::OrganizationLoader.new(@dir).load! }
    assert_match "Hermes 1 has docket 05007513, not 05007514", error.message
    assert_equal 0, LicensingStage.count
  end

  test "a licensing stage can name a plant a later file defines" do
    write_file("a-developer", org("A Developer", website: "https://developer.com", licensing: [ licensing ]))
    write_file("z-owner", org("Z Owner", website: "https://owner.com", facilities: [ item(name: "Hermes 1", type: "owns") ]))

    Seed::OrganizationLoader.new(@dir).load!

    assert_equal "Hermes 1", LicensingStage.sole.facility.name
  end

  test "a licensing stage for a plant the seed doesn't have fails the load and names it" do
    write_file("acme", org("Acme", website: "https://acme.com", licensing: [ licensing ]))

    error = assert_raises(Seed::OrganizationLoader::Error) { Seed::OrganizationLoader.new(@dir).load! }
    assert_match 'unknown facility "Hermes 1"', error.message
  end

  test "seed:check lists a licensing stage that isn't cited to an NRC record" do
    write_file("acme", org("Acme", website: "https://acme.com",
      facilities: [ item(name: "Hermes 1", type: "owns") ],
      licensing: [ licensing(source_url: "https://world-nuclear-news.org/articles/permit", quote: "A permit.") ]))

    problems = Seed::OrganizationLoader.new(@dir).licensing_source_problems

    assert_equal [ 'acme.yml: licensing "construction_permit" for facility "Hermes 1", docket 50-7513, ' \
      'isn\'t cited to an NRC record: "https://world-nuclear-news.org/articles/permit"' ], problems
  end

  test "seed:check names a design approval by its design" do
    write_file("acme", org("Acme", website: "https://acme.com",
      licensing: [ licensing(stage: "design_approval", design_name: "US460", facility: nil, nrc_docket: "52-048",
        source_url: "https://example.com/news") ]))

    assert_match 'acme.yml: licensing "design_approval" for design "US460", docket 52-048',
      Seed::OrganizationLoader.new(@dir).licensing_source_problems.sole
  end

  test "seed:check is quiet when every licensing stage is cited to an NRC record" do
    write_file("acme", org("Acme", website: "https://acme.com",
      facilities: [ item(name: "Hermes 1", type: "owns") ], licensing: [ licensing ]))

    assert_empty Seed::OrganizationLoader.new(@dir).licensing_source_problems
  end

  test "a unit given with its site loads under that site: one public plant, both units under it, on a fresh load and a re-seed" do
    write_file("holtec", org("Holtec International", website: "https://holtec.com", facilities: [
      item(name: "Indian Point 2", site: "Indian Point", type: "owns"), item(name: "Indian Point 3", site: "Indian Point", type: "owns") ]))
    write_file("hdi", org("Holtec Decommissioning International", website: "https://hdi.example.com", facilities: [
      item(name: "Indian Point 2", site: "Indian Point", type: "operates") ]))

    Seed::OrganizationLoader.new(@dir).load!

    site = Facility.find_by!(name: "Indian Point", parent_id: nil)
    units = Facility.where(name: [ "Indian Point 2", "Indian Point 3" ])
    assert_equal [ site.id ], units.pluck(:parent_id).uniq
    assert_equal 2, units.count, "one unit per name, shared by both companies"
    assert_equal [ "Indian Point" ], DirectoryListing.new(q: "Indian Point").plants.map(&:name)
    assert_equal 3, FacilityRelationship.where(facility: units).count

    Seed::OrganizationLoader.new(@dir).load!
    assert_equal 3, Facility.where("name LIKE 'Indian Point%'").count, "a re-seed makes nothing new"
  end

  test "a same-name plant without a site is taken in as the unit; one under another site fails the load" do
    stray = Facility.create!(name: "Duane Arnold 1")
    write_file("nextera", org("NextEra Energy", website: "https://nextera.example.com", facilities: [
      item(name: "Duane Arnold 1", site: "Duane Arnold Energy Center", type: "operates") ]))
    Seed::OrganizationLoader.new(@dir).load!
    assert_equal Facility.find_by!(name: "Duane Arnold Energy Center").id, stray.reload.parent_id

    other = Facility.create!(name: "Elsewhere")
    Facility.create!(name: "San Onofre 1", parent: other)
    write_file("sce", org("Southern California Edison", website: "https://sce.example.com", facilities: [
      item(name: "San Onofre 1", site: "San Onofre", type: "operates") ]))
    error = assert_raises(Seed::OrganizationLoader::Error) { Seed::OrganizationLoader.new(@dir).load! }
    assert_match "already a unit of another site (Elsewhere), not San Onofre", error.message
  end

  test "a unit may share its site's name; an alias under another site isn't moved; re-casing never renames" do
    write_file("ameren", org("Ameren", website: "https://ameren.example.com", facilities: [ item(name: "Callaway", site: "Callaway", type: "operates") ]))
    Seed::OrganizationLoader.new(@dir).load!
    site = Facility.find_by!(name: "Callaway", parent_id: nil)
    assert_equal [ site.id ], Facility.where(name: "Callaway").where.not(id: site.id).pluck(:parent_id)

    write_file("ameren", org("Ameren", website: "https://ameren.example.com", facilities: [ item(name: "CALLAWAY", site: "Callaway", type: "operates") ]))
    Seed::OrganizationLoader.new(@dir).load!
    assert_equal 2, Facility.where("LOWER(name) = 'callaway'").count
    assert_not Facility.exists?(name: "CALLAWAY"), "re-casing the entry doesn't rename the unit"

    other = Facility.create!(name: "Elsewhere")
    Facility.create!(name: "Elsewhere 2", parent: other).aliases.create!(alias: "SONGS 2")
    write_file("sce", org("Southern California Edison", website: "https://sce.example.com", facilities: [ item(name: "SONGS 2", site: "San Onofre", type: "operates") ]))
    error = assert_raises(Seed::OrganizationLoader::Error) { Seed::OrganizationLoader.new(@dir).load! }
    assert_match "already a unit of another site (Elsewhere), not San Onofre", error.message
  end

  test "a site named only through site: can take its details from facilities.yml" do
    write_file("holtec", org("Holtec International", website: "https://holtec.com", facilities: [ item(name: "Indian Point 2", site: "Indian Point", type: "owns") ]))
    File.write(facilities_file, { "facilities" => [ {
      "name" => "Indian Point", "state" => { "value" => "NY", "source_url" => "https://example.com/where", "quote" => "Indian Point is in New York." }
    } ] }.to_yaml)
    Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load!
    assert_equal "NY", Facility.find_by!(name: "Indian Point", parent_id: nil).state
  end

  test "an older same-name NRC unit never takes its site's details; a loose unit is taken in by its alias; new sites and units count as created" do
    Facility.create!(name: "Callaway", nrc_docket: "05000483")
    write_file("ameren", org("Ameren", website: "https://ameren.example.com", facilities: [ item(name: "Callaway 1", site: "Callaway", type: "operates") ]))
    File.write(facilities_file, { "facilities" => [ {
      "name" => "Callaway", "state" => { "value" => "MO", "source_url" => "https://example.com/where", "quote" => "Callaway is in Missouri." }
    } ] }.to_yaml)
    loader = Seed::OrganizationLoader.new(@dir, facilities: facilities_file)
    loader.load!
    site = Facility.find_by!(name: "Callaway", nrc_docket: nil)
    assert_equal "MO", site.state
    assert_nil Facility.find_by!(nrc_docket: "05000483").state, "the docketed record isn't the site"
    created = loader.results.dig(:facility, :created) || loader.results.dig("facility", "created")
    assert created.to_i >= 2, "the new site and unit count as created: #{loader.results.inspect}"

    loose = Facility.create!(name: "San Onofre 2")
    loose.aliases.create!(alias: "SONGS 2")
    write_file("sce", org("Southern California Edison", website: "https://sce.example.com", facilities: [ item(name: "SONGS 2", site: "San Onofre", type: "operates") ]))
    Seed::OrganizationLoader.new(@dir).load!
    assert_equal Facility.find_by!(name: "San Onofre").id, loose.reload.parent_id, "taken in by its alias, keeping its name"
    assert_not Facility.exists?(name: "SONGS 2")
  end

  test "a site spelled with other punctuation holds its EIA plant ID without a false collision; the preflight finds it as the load does (Copilot, #970)" do
    old = Facility.create!(name: "Acme-Station", eia_plant_id: "649")
    write_file("acme-fuel", org("Acme Fuel", website: "https://acmefuel.com", facilities: [ item(name: "Acme Station", type: "owns") ]))
    File.write(facilities_file, { "facilities" => [ { "name" => "Acme Station", "eia_plant_id" => "649" } ] }.to_yaml)
    loader = Seed::OrganizationLoader.new(@dir, facilities: facilities_file)
    assert_empty loader.plant_id_collisions
    loader.load!
    assert_equal [ old.id ], Facility.where(parent_id: nil).where("name ILIKE 'Acme%'").pluck(:id), "no second site"
    assert_equal [ "Acme Station", "649" ], old.reload.attributes.values_at("name", "eia_plant_id"), "nobody chose the other spelling: the file's stands"
  end

  test "a site under a former name is found beside a same-name NRC unit, in the preflight and the rename" do
    Facility.create!(name: "Callaway", nrc_docket: "05000483")
    old = Facility.create!(name: "Callaway Energy Center", eia_plant_id: "6153")
    write_file("ameren", org("Ameren", website: "https://ameren.example.com", facilities: [ item(name: "Callaway 1", site: "Callaway", type: "operates") ]))
    File.write(facilities_file, { "facilities" => [ { "name" => "Callaway", "other_names" => [ "Callaway Energy Center" ], "eia_plant_id" => "6153" } ] }.to_yaml)
    loader = Seed::OrganizationLoader.new(@dir, facilities: facilities_file)
    assert_empty loader.plant_id_collisions, "the former-name site is the target, not the NRC unit"
    loader.load!
    assert_equal "Callaway", old.reload.name, "renamed in place"
    assert_equal 1, Facility.where(name: "Callaway", nrc_docket: nil, parent_id: nil).count, "no duplicate site"
    assert_equal old.id, Facility.find_by!(name: "Callaway 1").parent_id
  end

  test "a short description loads with its source; a file without one leaves it; a second load changes nothing; over 40 is refused" do
    short = { text: "Uranium enrichment, including HALEU", source_url: "https://example.com/enrich", quote: "We enrich uranium, including HALEU." }
    write_file("acme-fuel", org("Acme Fuel, Inc.", website: "https://acmefuel.com", short_description: short))
    Seed::OrganizationLoader.new(@dir).load!
    acme = Organization.find_by!(slug: "acme-fuel")
    assert_equal "Uranium enrichment, including HALEU", acme.short_description
    assert Evidence.exists?(subject: acme, quote: "We enrich uranium, including HALEU.")

    again = Seed::OrganizationLoader.new(@dir).load!
    assert_equal 0, again.results[:organization][:changed], "the same text again is a restatement"

    write_file("acme-fuel", org("Acme Fuel, Inc.", website: "https://acmefuel.com"))
    Seed::OrganizationLoader.new(@dir).load!
    assert_equal "Uranium enrichment, including HALEU", acme.reload.short_description, "not stated: left as it is"

    write_file("acme-fuel", org("Acme Fuel, Inc.", website: "https://acmefuel.com", short_description: short.merge(text: "x" * 41)))
    assert_raises(StandardError) { Seed::OrganizationLoader.new(@dir).load! }
    assert_equal "Uranium enrichment, including HALEU", acme.reload.short_description
  end

  # What a person decided stands, whatever the file says.

  PERSON = "human:tosin".freeze

  def load_seed = Seed::OrganizationLoader.new(@dir, facilities: facilities_file).load!

  # A company with one of everything the files can state about it.
  def load_acme(**extra)
    Technology.find_or_create_by!(key: "smr", name: "Small modular reactor")
    write_file("bolt", org("Bolt", website: "https://bolt.com"))
    write_file("acme", acme_doc(**extra))
    load_seed
  end

  def acme_doc(**extra)
    terms = [ { key: "acme-ppa", agreement: "ppa", status: "signed", capacity_mw: 10 } ]
    org("Acme", website: "https://acme.com", roles: [ item(key: "fuel") ], technologies: [ item(key: "smr") ],
      relationships: [ item(to: "Bolt", type: "supplies") ],
      facilities: [ item(name: "Acme Plant", type: "owns", terms:) ],
      licensing: [ item(stage: "operating_licence", facility: "Acme Plant", nrc_docket: "05000999", effective_on: "2020-01-01",
        source_url: "https://www.nrc.gov/acme") ]).merge(extra)
  end

  def acme_facts
    [ OrganizationRole.sole, OrganizationTechnology.sole, Relationship.sole, FacilityRelationship.sole, DealTerm.sole, LicensingStage.sole ]
  end

  test "a fact of any kind a person rejected stays rejected, and is listed" do
    load_acme
    acme_facts.each { |fact| fact.reject!(by: PERSON, reason: "Not true") }
    before = acme_facts.map { |fact| [ fact.attributes, fact.verification_events.count, fact.evidence.count ] }

    again = load_seed

    assert_equal before, acme_facts.map { |fact| [ fact.attributes, fact.verification_events.count, fact.evidence.count ] }
    assert_includes again.left_alone, "acme: left relationship #{Relationship.sole.id} (Acme, supplies, Bolt) as it is: rejected by human:tosin on #{Date.current}"
    assert_equal 5, again.left_alone.size, "all but the term, which goes with its link"
    assert_equal 0, again.results[:organization_role].values.sum, "nothing written isn't counted"
  end

  test "a fact of any kind a person took off stays off" do
    load_acme
    acme_facts.each { |fact| fact.unpublish!(by: PERSON, reason: "No longer true") }
    again = load_seed

    assert acme_facts.all?(&:unpublished?)
    assert again.left_alone.all? { |line| line.include?("taken off by human:tosin") }, again.left_alone.inspect
  end

  test "a term taken off stays off under a link that stands" do
    load_acme
    DealTerm.sole.unpublish!(by: PERSON, reason: "Ended")
    again = load_seed

    assert DealTerm.sole.unpublished?
    assert FacilityRelationship.sole.verified?
    assert_match "(acme-ppa)", again.left_alone.sole
  end

  test "a brand-new fact still loads beside one a person rejected" do
    load_acme
    OrganizationRole.sole.reject!(by: PERSON)
    write_file("acme", acme_doc(roles: [ item(key: "fuel"), item(key: "enrichment", quote: "Acme enriches uranium.") ],
      facilities: [ item(name: "Acme Plant", type: "owns"), item(name: "New Plant", type: "owns") ]))
    write_file("newco", org("Newco", website: "https://newco.com"))
    again = load_seed

    assert_equal({ "fuel" => "rejected", "enrichment" => "verified" },
      OrganizationRole.all.to_h { |row| [ row.role.key, row.verification_status ] })
    assert Facility.find_by!(name: "New Plant").verified?
    assert_equal 2, FacilityRelationship.where(verification_status: "verified").count
    assert Organization.find_by!(slug: "newco").verified?
    assert_equal 1, again.results[:organization_role][:created]
  end

  test "a fact a person took off and put back loads as before" do
    load_acme
    role = OrganizationRole.sole
    role.unpublish!(by: PERSON, reason: "Mistake")
    role.reload
    role.verify!(by: PERSON, reason: "Put back")
    again = load_seed

    assert role.reload.verified?
    assert_empty again.left_alone
    assert_equal 1, again.results[:organization_role][:unchanged]
  end

  test "a pipeline's rejection doesn't outrank a file Tosin approved" do
    load_acme
    role = OrganizationRole.sole
    role.update_columns(verification_status: "rejected", verified_by: "agent:verifier/test")
    load_seed

    assert role.reload.verified?
  end

  test "a rejection that doesn't say who made it stands" do
    load_acme
    role = OrganizationRole.sole
    role.update_columns(verification_status: "rejected", verified_by: nil)
    again = load_seed

    assert role.reload.rejected?
    assert_match "rejected by a person", again.left_alone.sole
  end

  test "a company a person took off stays off, with nothing in its file added; links to it don't stop the load" do
    load_acme
    acme = Organization.find_by!(slug: "acme")
    acme.unpublish!(by: PERSON, reason: "Not nuclear")
    write_file("acme", acme_doc(roles: [ item(key: "enrichment") ]))
    write_file("bolt", org("Bolt", website: "https://bolt.com", relationships: [ item(to: "Acme", type: "supplies") ]))
    loader = Seed::OrganizationLoader.new(@dir, facilities: facilities_file)
    assert_empty loader.collisions
    loader.load!

    assert acme.reload.unpublished?
    assert_equal [ "fuel" ], acme.organization_roles.map { |row| row.role.key }
    assert_match(/\Aacme: left organization #{acme.id} \(Acme\) as it is: taken off/, loader.left_alone.first)
  end

  test "a company a person merged away stays merged: its file neither stops the load nor renames the one kept" do
    load_acme
    write_file("bolt", org("Bolt", website: "https://bolt.com", relationships: [ item(to: "Acme", type: "supplies") ]))
    load_seed
    acme, bolt = Organization.find_by!(slug: "acme"), Organization.find_by!(slug: "bolt")
    assert Directory::FactWriter.merge_organization(from_id: acme.id, into_id: bolt.id, by: PERSON).ok?
    loader = Seed::OrganizationLoader.new(@dir, facilities: facilities_file)
    assert_empty loader.collisions, "its names belong to the kept one now"
    loader.load!

    assert acme.reload.unpublished?
    assert_equal "Bolt", bolt.reload.name
    assert_equal "bolt", bolt.slug
    assert_includes loader.left_alone.first, "merged into organization #{bolt.id} by human:tosin"
    assert_empty Relationship.where(verification_status: "verified"), "no link to itself"

    # Its file deleted since: Bolt's link to it still doesn't stop the load.
    File.delete(File.join(@dir, "acme.yml"))
    assert_nothing_raised { load_seed }
  end

  test "a link a person rejected before the company was merged away isn't made again on the one kept" do
    write_file("carbon", org("Carbon", website: "https://carbon.com"))
    load_acme
    Relationship.sole.reject!(by: PERSON)
    bolt, carbon = Organization.find_by!(slug: "bolt"), Organization.find_by!(slug: "carbon")
    assert Directory::FactWriter.merge_organization(from_id: bolt.id, into_id: carbon.id, by: PERSON).ok?
    load_seed
    assert Relationship.sole.rejected?

    # The file stating it of the kept company by its own name is another fact.
    write_file("acme", acme_doc(relationships: [ item(to: "Carbon", type: "supplies") ]))
    load_seed
    assert_equal %w[rejected verified], Relationship.order(:id).pluck(:verification_status)
  end

  test "a plant a person merged away stays merged; its links go to the one kept, whose details stand" do
    write_file("bolt", org("Bolt", website: "https://bolt.com", facilities: [ item(name: "Bolt Station", type: "operates") ]))
    File.write(facilities_file, { "facilities" => [ { "name" => "Acme Plant", "eia_plant_id" => "77",
      "city" => { "value" => "Aville", "source_url" => "https://example.com/a", "quote" => "Acme Plant is in Aville." } } ] }.to_yaml)
    Technology.find_or_create_by!(key: "smr", name: "Small modular reactor")
    write_file("acme", acme_doc)
    load_seed
    from, into = Facility.find_by!(name: "Acme Plant"), Facility.find_by!(name: "Bolt Station")
    into.update_columns(city: "Bville")
    assert Directory::FactWriter.merge_facility(from_id: from.id, into_id: into.id, by: PERSON).ok?
    count = Facility.count
    loader = Seed::OrganizationLoader.new(@dir, facilities: facilities_file)
    assert_empty loader.collisions, "its EIA plant ID is the kept one's now"
    loader.load!

    assert from.reload.unpublished?
    assert_equal [ "Bolt Station", "Bville" ], into.reload.values_at(:name, :city)
    assert_equal count, Facility.count
    assert_equal [ into.id ], FacilityRelationship.where(verification_status: "verified").distinct.pluck(:facility_id)
    assert_includes loader.left_alone.join, "merged into facility #{into.id}"
  end

  test "a plant a person rejected under a former name isn't made again under the new one, nor its links or stage" do
    load_acme
    plant, count = Facility.find_by!(name: "Acme Plant"), Facility.count
    plant.reject!(by: PERSON)
    write_file("acme", acme_doc(facilities: [ item(name: "Acme Energy Center", type: "owns") ],
      licensing: [ item(stage: "operating_licence", facility: "Acme Energy Center", nrc_docket: "05000999", effective_on: "2020-01-01",
        source_url: "https://www.nrc.gov/acme") ]))
    File.write(facilities_file, { "facilities" => [ { "name" => "Acme Energy Center", "other_names" => [ "Acme Plant" ] } ] }.to_yaml)
    load_seed

    assert_equal count, Facility.count
    assert plant.reload.rejected?
    assert_equal "Acme Plant", plant.name
  end

  test "units under a site a person merged away stay under the one kept; none is added under a site they took off" do
    file = ->(*units) { write_file("acme", org("Acme", website: "https://acme.com", facilities: units.map { |name| item(name:, site: "Acme Site", type: "owns") })) }
    file.("Unit 1", "Unit 2")
    write_file("bolt", org("Bolt", website: "https://bolt.com", facilities: [ item(name: "Bolt Site", type: "operates") ]))
    load_seed
    from, into = Facility.find_by!(name: "Acme Site"), Facility.find_by!(name: "Bolt Site")
    Facility.find_by!(name: "Unit 2").reject!(by: PERSON)
    count = Facility.count
    assert Directory::FactWriter.merge_facility(from_id: from.id, into_id: into.id, by: PERSON).ok?
    load_seed
    assert from.reload.unpublished?
    assert_equal({ "Unit 1" => "verified", "Unit 2" => "rejected" }, into.children.to_h { |unit| [ unit.name, unit.verification_status ] })
    assert_equal count, Facility.count

    into.unpublish!(by: PERSON, reason: "Never built")
    file.("Unit 1", "Unit 3")
    load_seed
    assert into.reload.unpublished?
    assert_not Facility.exists?(name: "Unit 3")
  end

  test "a link to a merged company by another name its file gives it isn't made again either, nor is a plant's" do
    write_file("carbon", org("Carbon", website: "https://carbon.com", facilities: [ item(name: "Carbon Station", type: "operates") ]))
    Technology.find_or_create_by!(key: "smr", name: "Small modular reactor")
    write_file("bolt", org("Bolt", website: "https://bolt.com", aliases: [ "Bolt Fuels" ]))
    File.write(facilities_file, { "facilities" => [ { "name" => "Acme Plant", "other_names" => [ "Acme One" ] } ] }.to_yaml)
    write_file("acme", acme_doc(licensing: [], relationships: [ item(to: "Bolt Fuels", type: "supplies") ]))
    load_seed
    owns = FacilityRelationship.find_by!(relationship_type: "owns")
    [ Relationship.sole, owns ].each { |link| link.reject!(by: PERSON) }
    company, plant = ->(name) { Organization.find_by!(name:).id }, ->(name) { Facility.find_by!(name:).id }
    assert Directory::FactWriter.merge_organization(from_id: company.("Bolt"), into_id: company.("Carbon"), by: PERSON).ok?
    assert Directory::FactWriter.merge_facility(from_id: plant.("Acme Plant"), into_id: plant.("Carbon Station"), by: PERSON).ok?
    write_file("acme", acme_doc(licensing: [], relationships: [ item(to: "Bolt Fuels", type: "supplies") ],
      facilities: [ item(name: "Acme Plant", type: "owns"), item(name: "Acme One", type: "owns") ]))
    load_seed

    assert Relationship.sole.rejected?
    assert owns.reload.rejected?
    assert_equal 1, FacilityRelationship.where(relationship_type: "owns").count
  end

  test "a plant merged away under a former name doesn't rename the one kept, or change its details" do
    write_file("bolt", org("Bolt", website: "https://bolt.com", facilities: [ item(name: "Bolt Station", type: "operates", status: "operating") ]))
    Technology.find_or_create_by!(key: "smr", name: "Small modular reactor")
    write_file("acme", acme_doc(licensing: []))
    load_seed
    from, into = Facility.find_by!(name: "Acme Plant"), Facility.find_by!(name: "Bolt Station")
    assert Directory::FactWriter.merge_facility(from_id: from.id, into_id: into.id, by: PERSON).ok?
    write_file("acme", acme_doc(licensing: [], facilities: [ item(name: "Acme Energy Center", type: "owns", status: "planned", city: "Aville") ]))
    File.write(facilities_file, { "facilities" => [ { "name" => "Acme Energy Center", "other_names" => [ "Acme Plant" ],
      "city" => { "value" => "Aville", "source_url" => "https://example.com/a", "quote" => "Acme Plant is in Aville." } } ] }.to_yaml)
    count = Facility.count
    load_seed

    assert_equal [ "Bolt Station", "operating", nil ], into.reload.values_at(:name, :status, :city)
    assert_equal count, Facility.count
    assert_equal [ into.id ], FacilityRelationship.where(verification_status: "verified").distinct.pluck(:facility_id)
  end

  test "a merged plant's company file doesn't change the one kept" do
    write_file("acme", org("Acme", website: "https://acme.com", facilities: [ item(name: "Acme Plant", type: "owns", status: "planned") ]))
    write_file("bolt", org("Bolt", website: "https://bolt.com", facilities: [ item(name: "Bolt Station", type: "operates", status: "operating") ]))
    load_seed
    from, into = Facility.find_by!(name: "Acme Plant"), Facility.find_by!(name: "Bolt Station")
    assert Directory::FactWriter.merge_facility(from_id: from.id, into_id: into.id, by: PERSON).ok?
    before = [ into.reload.attributes, into.evidence.count ]
    again = load_seed

    assert_equal before, [ into.reload.attributes, into.evidence.count ]
    assert_match "merged into facility #{into.id}", again.left_alone.sole
    assert_equal 2, into.facility_relationships.where(verification_status: "verified").count
  end

  test "a duplicate merged into the plant the file means leaves that plant's own details to the file" do
    write_file("acme", org("Acme", website: "https://acme.com", facilities: [ item(name: "Acme Plant", type: "owns") ]))
    load_seed
    plant = Facility.find_by!(name: "Acme Plant")
    copy = Facility.create!(name: "Acme Nuclear Plant", verification_status: "verified", verified_by: PERSON, verified_at: Time.current)
    assert Directory::FactWriter.merge_facility(from_id: copy.id, into_id: plant.id, by: PERSON).ok?
    write_file("acme", org("Acme", website: "https://acme.com", facilities: [ item(name: "Acme Nuclear Plant", type: "owns", status: "operating") ]))
    File.write(facilities_file, { "facilities" => [ { "name" => "Acme Nuclear Plant", "other_names" => [ "Acme Plant" ] } ] }.to_yaml)
    again = load_seed

    assert_equal "operating", plant.reload.status
    assert_empty again.left_alone
  end

  test "a plant a person renamed, with a duplicate merged in, still takes its details from the file" do
    write_file("acme", org("Acme", website: "https://acme.com", facilities: [ item(name: "Acme Plant", type: "owns") ]))
    File.write(facilities_file, { "facilities" => [ { "name" => "Acme Plant", "other_names" => [ "Acme Center" ] } ] }.to_yaml)
    load_seed
    plant = Facility.find_by!(name: "Acme Plant")
    plant.aliases.destroy_all
    copy = Facility.create!(name: "Acme Center", verification_status: "verified", verified_by: PERSON, verified_at: Time.current)
    assert Directory::FactWriter.merge_facility(from_id: copy.id, into_id: plant.id, by: PERSON).ok?
    assert Directory::FactWriter.write(:facility, { id: plant.id, name: "Acme Station" },
      verification: { status: "verified", by: PERSON, reason: "Its name now" }).ok?
    write_file("acme", org("Acme", website: "https://acme.com", facilities: [ item(name: "Acme Plant", type: "owns", status: "operating") ]))
    again = load_seed

    assert_equal [ "Acme Station", "operating" ], plant.reload.values_at(:name, :status)
    assert_empty again.left_alone
  end

  test "a company link closed as a duplicate by a merge doesn't change the one kept, nor do its terms" do
    write_file("bolt", org("Bolt", website: "https://bolt.com"))
    write_file("carbon", org("Carbon", website: "https://carbon.com"))
    terms = ->(mw) { [ { key: "acme-deal", agreement: "ppa", status: "signed", capacity_mw: mw } ] }
    write_file("acme", org("Acme", website: "https://acme.com", relationships: [
      item(to: "Carbon", type: "supplies", description: "Fuel for Carbon", terms: terms.(20)),
      item(to: "Bolt", type: "supplies", description: "Fuel for Bolt", quote: "Acme supplies Bolt.", terms: terms.(10)) ]))
    load_seed
    from, into = Organization.find_by!(slug: "bolt"), Organization.find_by!(slug: "carbon")
    assert Directory::FactWriter.merge_organization(from_id: from.id, into_id: into.id, by: PERSON).ok?
    assert_kept_link_stands Relationship.find_by!(to_organization: into)
  end

  test "a plant link closed as a duplicate by a merge doesn't change the one kept, nor do its terms" do
    terms = ->(mw) { [ { key: "acme-deal", agreement: "ppa", status: "signed", capacity_mw: mw } ] }
    write_file("acme", org("Acme", website: "https://acme.com", facilities: [
      item(name: "Bolt Station", type: "owns", terms: terms.(20)),
      item(name: "Acme Plant", type: "owns", note: "Redesign announced", quote: "Acme owns Acme Plant.", terms: terms.(10)) ]))
    load_seed
    from, into = Facility.find_by!(name: "Acme Plant"), Facility.find_by!(name: "Bolt Station")
    assert Directory::FactWriter.merge_facility(from_id: from.id, into_id: into.id, by: PERSON).ok?
    assert_kept_link_stands FacilityRelationship.find_by!(facility: into)
  end

  test "the kept company's or plant's own entry still loads by a name a duplicate merged into it also had" do
    human = { verification_status: "verified", verified_by: PERSON, verified_at: Time.current }
    write_file("carbon", org("Carbon", website: "https://carbon.com"))
    write_file("acme", org("Acme", website: "https://acme.com", relationships: [ item(to: "Carbon", type: "supplies") ],
      facilities: [ item(name: "Acme Plant", type: "owns") ]))
    load_seed
    acme, carbon, plant = Organization.find_by!(slug: "acme"), Organization.find_by!(slug: "carbon"), Facility.find_by!(name: "Acme Plant")
    copy, site = Organization.create!(name: "Carbon Holdings", **human), Facility.create!(name: "Acme Center", **human)
    copies = [ Relationship.create!(from_organization: acme, to_organization: copy, relationship_type: "supplies", **human),
      FacilityRelationship.create!(organization: acme, facility: site, relationship_type: "owns", **human) ]
    copies.each { |link| DealTerm.create!(link:, term_type: "offtake", external_id: "acme-deal", agreement: "ppa", capacity_mw: 5, status: "signed", **human) }
    links = [ Relationship.find_by!(to_organization: carbon), FacilityRelationship.find_by!(facility: plant) ]
    links.each { |link| DealTerm.create!(link:, term_type: "offtake", external_id: "acme-deal", agreement: "ppa", capacity_mw: 5, status: "signed", **human) }
    assert Directory::FactWriter.merge_organization(from_id: copy.id, into_id: carbon.id, by: PERSON).ok?
    assert Directory::FactWriter.merge_facility(from_id: site.id, into_id: plant.id, by: PERSON).ok?
    assert copies.all? { |link| link.reload.rejected? }

    terms = [ { key: "acme-deal", agreement: "ppa", status: "signed", capacity_mw: 10 } ]
    write_file("carbon", org("Carbon", website: "https://carbon.com", aliases: [ "Carbon Holdings" ], facilities: [ item(name: "Acme Plant", type: "operates") ]))
    write_file("acme", org("Acme", website: "https://acme.com", relationships: [ item(to: "Carbon Holdings", type: "supplies", description: "Fuel", terms:) ],
      facilities: [ item(name: "Acme Center", type: "owns", note: "Since 2020", terms:) ]))
    File.write(facilities_file, { "facilities" => [ { "name" => "Acme Plant", "other_names" => [ "Acme Center" ] } ] }.to_yaml)
    again = load_seed

    assert_equal [ "Fuel", "Since 2020" ], links.map { |link| link.reload.description }
    assert_equal [ 10, 10 ], links.map { |link| DealTerm.find_by!(link:).capacity_mw.to_i }
    assert_empty again.left_alone
  end

  test "a term added later to a link a person rejected before the merge isn't put on the link kept" do
    write_file("bolt", org("Bolt", website: "https://bolt.com"))
    write_file("carbon", org("Carbon", website: "https://carbon.com"))
    supplies = ->(terms) { write_file("acme", org("Acme", website: "https://acme.com", relationships: [ item(to: "Carbon", type: "supplies"), item(to: "Bolt", type: "supplies", terms:) ])) }
    supplies.([])
    load_seed
    from, into = Organization.find_by!(slug: "bolt"), Organization.find_by!(slug: "carbon")
    Relationship.find_by!(to_organization: from).reject!(by: PERSON, reason: "Not true")
    assert Directory::FactWriter.merge_organization(from_id: from.id, into_id: into.id, by: PERSON).ok?
    supplies.([ { key: "new-deal", agreement: "ppa", status: "signed", capacity_mw: 7 } ])
    load_seed

    assert_equal 0, DealTerm.count
  end

  # Two loads leave the link and its term exactly as the merge did.
  def assert_kept_link_stands(link)
    term = DealTerm.published.find_by!(link_type: link.class.name, link_id: link.id)
    state = -> { [ link.reload, term.reload ].map { |fact| [ fact.attributes, fact.evidence.count, fact.verification_events.count ] } }
    before = state.call
    2.times { assert_match "rejected by human:tosin", load_seed.left_alone.join }
    assert_equal before, state.call
  end
end
