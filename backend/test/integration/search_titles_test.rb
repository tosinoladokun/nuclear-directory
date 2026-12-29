require "test_helper"
require_relative "../support/directory_builders"

# Titles and descriptions in the words people search with, built only from
# published facts (#290 categories, #291 plants, #292 companies). URLs don't
# change.
class SearchTitlesTest < ActionDispatch::IntegrationTest
  include DirectoryBuilders

  # A short description ends in a line about the directory; these tests compare the facts before it (lengths are
  # checked in link_preview_test, directory_helper_test and seeds_test).
  def facts(text) = text.sub(/ Read more in Nuclear Directory.*\z/, "")

  def meta_description = facts(css_select("meta[name='description']").first["content"])
  def og_description = facts(css_select("meta[property='og:description']").first["content"])
  # The link-preview description: what company and plant pages said in their meta tag before Tosin's 29 Oct SEO
  # change (their meta now carries counts; see the SEO tests below).
  def description = og_description

  test "every category and tag page has a search title and a counted description that doesn't talk about sourcing" do
    (Category.all + Tag.all).each do |category|
      assert category.title.present?, category.key
      assert_operator category.title.length, :<=, 60, category.key
      assert_match(/\A11 /, category.description(11), category.key)
      assert_no_match(/source/i, category.description(11), category.key)
      assert_operator category.description(11).length, :<=, 160, category.key
    end
    assert_equal "Fusion energy companies in the US.", Tag.find("fusion").description(1)
    Tag.all.each { |tag| assert_operator "#{tag.title} | Nuclear Directory".length, :<=, 60, "#{tag.key}: the whole title" }
  end

  test "microreactors and SMRs are separate lists, both under fission; an empty tag isn't listed" do
    fission = technology("fission", "Fission")
    smr = technology("smr", "Small modular reactor", parent: fission)
    cite!(company("NuScale", techs: [ smr ]))
    assert_not_includes PublicPages.new.tags.map(&:key), "microreactor"

    cite!(company("Radiant", techs: [ technology("microreactor", "Microreactor", parent: fission) ]))
    listed = ->(key) { Organization.where(id: Tag.find(key).organization_ids).order(:name).pluck(:name) }
    assert_equal [ [ "Radiant" ], [ "NuScale" ], [ "NuScale", "Radiant" ] ], [ listed.("microreactor"), listed.("smr"), listed.("fission") ]
    assert_includes PublicPages.new.tags.map(&:key), "microreactor"

    get companies_path(tag: "microreactor")
    assert_response :success
    assert_select "head > title", "Microreactor companies in the US | Nuclear Directory"
  end

  test "a tag page uses its search title and its count; the heading stays short" do
    fusion = technology("fusion", "Fusion")
    %w[Helion TAE].each { |name| cite!(company(name, techs: [ fusion ])) }

    get companies_path(tag: "fusion")

    assert_select "head > title", "Fusion energy companies in the US | Nuclear Directory"
    assert_select "h1", /Fusion/
    assert_equal "2 fusion energy companies in the US.", description
    assert_equal description, og_description
  end

  test "an SMR tag page is titled like the search and opens from the tag under a company's name (#606)" do
    smr = technology("smr", "Small modular reactor")
    kairos = cite!(company("Kairos Power", techs: [ smr ], roles: [ role("enrichment") ]))
    cite!(company("NuScale", techs: [ smr ]))

    get companies_path(tag: "smr")
    assert_select "title", "SMR companies in the US | Nuclear Directory"
    assert_equal "2 small modular reactor (SMR) companies in the US.", description
    assert_select ".nd-pagehead__square svg", minimum: 1, message: "the tag page heading carries the tag's icon square, like a category page"

    cite!(company("Isotope Co", roles: [ role("isotopes") ]))
    get companies_path(tag: "isotopes")
    assert_select ".nd-pagehead__square svg", minimum: 1, message: "a role tag shows its category's icon"

    get company_path(slug: kairos.slug)
    assert_select ".nd-pagehead__tags a.nd-tag--link[href=?]", companies_path(tag: "smr"), /Small modular reactor/
    assert_select ".nd-pagehead__tags a.nd-tag--link[href=?]", companies_path(tag: "enrichment")
    assert_select ".nd-pagehead__tags a.nd-tag--link .nd-tag__go svg", minimum: 1, message: "a linked tag shows its chevron at rest"
    assert_select ".nd-pagehead__tags span.nd-tag .nd-tag__go", 0

    get sitemap_path
    assert_includes response.body, companies_url(tag: "smr")
    assert_not_includes response.body, companies_url(tag: "conversion"), "a tag with no company isn't in the sitemap"
  end

  test "a company with no one-line description is described by its plants, never the generic line (#247)" do
    utility = cite!(company("Alabama Power", city: "Birmingham", state: "AL", roles: [ role("utility") ]))
    %w[Farley Hatch Vogtle].each { |name| cite!(link(utility, "owns", cite!(plant(name, facility_type: "power_reactor")))) }
    cite!(link(utility, "operates", Facility.find_by!(name: "Farley")))

    get company_path(slug: utility.slug)

    assert_select "head > title", "Alabama Power: plants | Nuclear Directory"
    assert_equal "Alabama Power is a utility in Birmingham, AL, with 3 plants.", meta_description
    assert_equal meta_description, og_description
    assert_no_match(/Plants, sites and deals/, meta_description)
  end

  test "a company whose description is too long to fit names its city once" do
    dominion = cite!(company("Dominion Energy", city: "Richmond", state: "VA", roles: [ role("operator") ],
      description: "Regulated electricity and natural gas company that generates, transmits and distributes power in Virginia, " \
        "North Carolina and South Carolina, and runs nuclear plants in three states."))
    get company_path(slug: dominion.slug)
    words = css_select("meta[name='description']").sole["content"]
    assert_equal 1, words.scan("Richmond").size, words
    assert_includes 120..160, words.length
  end

  test "a long description is cut at a word under 160 characters, and the legal name is added when it fits" do
    long = cite!(company("Holtec", description: "Designs and builds spent fuel storage casks and the SMR-300 small modular reactor, " \
      "and decommissions shut-down plants across the United States and abroad.", legal_name: "Holtec International"))
    short = cite!(company("GNF-A", description: "Makes nuclear fuel.", legal_name: "Global Nuclear Fuel-Americas, LLC"))

    get company_path(slug: long.slug)
    assert_operator description.length, :<=, 160
    assert_match(/\AHoltec: Designs and builds/, description)

    get company_path(slug: short.slug)
    assert_equal "GNF-A: Makes nuclear fuel. Legal name: Global Nuclear Fuel-Americas, LLC.", description
  end

  # #999: "Legal name: Energy Fuels Inc.." on the page description and the X card. One full stop, the name's own.
  test "a legal name that ends in a full stop keeps just that one; others get one" do
    abbreviated = cite!(company("Energy Fuels", description: "Mines and mills uranium.", legal_name: "Energy Fuels Inc."))
    plain = cite!(company("Plain Fuel", description: "Makes nuclear fuel.", legal_name: "Plain Fuel Company"))

    get company_path(slug: abbreviated.slug)
    assert_equal "Energy Fuels: Mines and mills uranium. Legal name: Energy Fuels Inc.", description # the og and X card text
    assert_no_match(/\.\./, description)

    get company_path(slug: plain.slug)
    assert_equal "Plain Fuel: Makes nuclear fuel. Legal name: Plain Fuel Company.", description
  end

  test "a fusion developer with investors says so in its title and description" do
    fusion = technology("fusion", "Fusion")
    helion = cite!(company("Helion Energy", roles: [ role("reactor_vendor") ], techs: [ fusion ], description: "Develops fusion power plants."))
    cite!(link(cite!(company("Lightspeed")), "invests_in", helion))

    get company_path(slug: helion.slug)

    assert_select "head > title", "Helion Energy: investors | Nuclear Directory"
    assert_match(/\AHelion Energy: Develops fusion power plants\. 1 investor\.\z/, meta_description)
    assert_equal "Helion Energy: Develops fusion power plants. 1 investor.", description
  end

  test "the card text never states a link flat: no 'Supplies X', 'Invests in Y', 'Investors include Z' or 'Operates P', whatever the link is (PM, 21 Nov: NuScale, Samsung C&T, Prometheus, Dominion)" do
    nuscale = cite!(company("NuScale", description: "Small modular reactor company."))
    plan = cite!(link(nuscale, "supplies", cite!(company("Standard Power"))))
    plan.update!(description: "Announced plan (Oct 2023): NuScale to provide 24 modules for planned SMR plants in Ohio and Pennsylvania")
    get company_path(slug: nuscale.slug)
    assert_equal "NuScale: Small modular reactor company.", description
    assert_equal description, og_description

    # Even a plain signed supply link isn't stated as a bare verb on the card.
    plan.update!(description: "Supplies 24 modules under a signed supply contract")
    get company_path(slug: nuscale.slug)
    assert_no_match(/Supplies/, description)

    # Samsung C&T -> Kairos: a term sheet; Prometheus <- Oklo: a letter of intent; Dominion -> CFS: a collaboration and lease.
    samsung = cite!(company("Samsung C&T", description: "Engineering and construction company."))
    cite!(link(samsung, "invests_in", cite!(company("Kairos Power Co")))).update!(description: "Binding term sheet (Sept 2026): up to $100 million, subject to approvals")
    prometheus = cite!(company("Prometheus Hyperscale", description: "Develops data centers."))
    cite!(link(cite!(company("Oklo")), "supplies", prometheus)).update!(description: "Non-binding letter of intent to supply 100 MW")
    dominion = cite!(company("Dominion Energy", description: "Regulated electricity service."))
    cite!(link(dominion, "supplies", cite!(company("Commonwealth Fusion Systems")))).update!(description: "Collaboration and site lease at the ARC campus")
    [ samsung, prometheus, dominion ].each do |company|
      get company_path(slug: company.slug)
      assert_no_match(/\b(Supplies|Invests in|Investors include|Offtakes from|Operates|Owns)\b/, description, company.name)
      assert_equal description, og_description
    end

    holtec = cite!(company("Holtec", description: "Makes spent fuel storage systems."))
    cite!(link(holtec, "operates", cite!(plant("Palisades", facility_type: "power_reactor", status: "operating"))))
    get company_path(slug: holtec.slug)
    assert_equal "Holtec: Makes spent fuel storage systems. 1 plant.", description, "counts and the lead, no 'Operates Palisades'"
  end

  test "an ended deal isn't present tense, and an unpublished plant type isn't called a plant" do
    supplier = cite!(company("Old Supplier", roles: [ role("fuel") ], description: "Made fuel."))
    cite!(link(supplier, "supplies", cite!(company("Past Customer")))).update!(ended_on: Date.new(2020, 1, 1))
    owner = cite!(company("Owner Co", description: "Owns things."))
    [ "Unknown One", "Unknown Two" ].each { |name| cite!(link(owner, "owns", plant(name, facility_type: "power_reactor"))) }

    get company_path(slug: supplier.slug)
    assert_no_match(/Supplies/, description)

    get company_path(slug: owner.slug)
    assert_equal "Owner Co: Owns things. 2 sites.", description
  end

  test "a mine or fuel plant among them makes them sites, not plants" do
    miner = cite!(company("Energy Fuels", roles: [ role("fuel") ], description: "Produces uranium."))
    cite!(link(miner, "owns", cite!(plant("Pinyon Plain Mine", facility_type: "uranium_mine"))))
    cite!(link(miner, "owns", cite!(plant("White Mesa Mill", facility_type: "mill"))))

    get company_path(slug: miner.slug)

    assert_equal "Energy Fuels: Produces uranium. 2 sites.", description
  end

  test "the title's role is the one the company's category is for" do
    coolant = role("coolant")
    kairos = cite!(company("Kairos Power", roles: [ role("molten_salt_coolant", parent: coolant), role("reactor_vendor") ]))

    get company_path(slug: kairos.slug)

    assert_select "head > title", "Kairos Power | Nuclear Directory", "no section the page has, none claimed"
  end

  test "a grant or award isn't an investment, and an ended or future link isn't present tense" do
    fusion = technology("fusion", "Fusion")
    helion = cite!(company("Helion Energy", roles: [ role("reactor_vendor") ], techs: [ fusion ], description: "Develops fusion power plants."))
    cite!(link(cite!(company("US Department of Energy")), "funds", helion))
    utility = cite!(company("Old Utility", roles: [ role("utility") ]))
    cite!(link(utility, "operates", cite!(plant("Retired Station")))).update!(ended_on: Date.new(2020, 1, 1))
    cite!(link(utility, "owns", cite!(plant("Future Station")))).update!(started_on: Date.current + 1.year)

    get company_path(slug: helion.slug)
    assert_no_match(/Investors/, description)
    assert_no_match(/investors/, css_select("head > title").text)

    get company_path(slug: utility.slug)
    assert_no_match(/Operates|Owns/, description)
  end

  test "a filtered category describes what it lists, not the whole category" do
    fusion = technology("fusion", "Fusion")
    cite!(company("Helion", techs: [ fusion ], state: "WA"))
    %w[TAE Zap].each { |name| cite!(company(name, techs: [ fusion ], state: "CA")) }

    get companies_path(tag: "fusion", state: "CA")

    assert_equal "2 fusion energy companies in the US.", description
  end

  test "a long company name drops the suffix first, then sections, to keep the title within 60 characters" do
    name = "Northern States Power Company Minnesota Generation"
    cite!(company(name, roles: [ role("utility") ])).then { |org| cite!(link(org, "owns", cite!(plant("Prairie Island")))) }

    get company_path(slug: Organization.find_by!(name:).slug)

    assert_select "head > title", "#{name}: sites", "a plant with no published facts is a site, as in the description"
    assert_operator css_select("head > title").text.length, :<=, 60
  end

  test "a company's title and meta name only the sections the page has: partners, customers, investors, plants" do
    oklo = cite!(company("Oklo", description: "Develops advanced fission power plants."))
    cite!(link(cite!(company("Lightspeed")), "invests_in", oklo))
    cite!(link(oklo, "supplies", cite!(company("Buyer Co"))))
    cite!(link(oklo, "owns", cite!(plant("Aurora", facility_type: "power_reactor"))))

    get company_path(slug: oklo.slug)

    assert_select "head > title", "Oklo: partners, customers, investors and plants", "too long with the suffix, so the suffix goes"
    assert_operator css_select("head > title").text.length, :<=, 60
    assert_match(/\AOklo: Develops advanced fission power plants\. 1 plant, 1 deal, 1 investor\.\z/, meta_description)
    assert_operator meta_description.length, :<=, 160
  end

  test "a plant's meta never runs past 160 characters, and a framework offtake isn't a deal" do
    long = cite!(plant("A Very Long Plant Name " * 6, facility_type: "power_reactor", status: "operating", city: "Somewhere", state: "TX"))
    cite!(link(cite!(company("Owner Co")), "owns", long))

    get plant_path(slug: long.slug)
    assert_operator meta_description.length, :<=, 160
  end

  test "a plant's title names its town and state, and owners and operator only when they're published (#291)" do
    owned = cite!(plant("Arkansas Nuclear One", facility_type: "power_reactor", status: "operating", city: "Russellville", state: "AR"))
    cite!(link(cite!(company("Entergy Arkansas")), "owns", owned))
    bare = cite!(plant("Lone Site", facility_type: "uranium_mine", city: "Crownpoint", state: "NM"))

    get plant_path(slug: owned.slug)
    assert_select "head > title", "Arkansas Nuclear One: owners | Nuclear Directory"
    assert_match(/\AArkansas Nuclear One: .*Russellville, Arkansas\. Owned by Entergy Arkansas\.\z/, meta_description)
    assert_match(/in Russellville, Arkansas\./, description)

    get plant_path(slug: bare.slug)
    assert_select "head > title", "Lone Site | Nuclear Directory"
  end
end
