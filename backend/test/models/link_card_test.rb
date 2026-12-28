require "test_helper"

# The link-preview cards (#245), in the site's look (Design's spec, approved by Tosin 28 Dec 2026).
class LinkCardTest < ActiveSupport::TestCase
  # Stands in for PlantProfile: only what for_plant reads.
  Plant = Struct.new(:name, :status, :facility_type, :city, :state, :units, :capacity_mw, :operators, :owners, keyword_init: true) do
    def current_companies_for(type) = { "operates" => operators, "owns" => owners }.fetch(type).to_a.map { |name| Struct.new(:name).new(name) }
  end

  Unit = Struct.new(:status)

  def vogtle(**overrides)
    Plant.new(name: "Plant Vogtle", facility_type: "power_reactor", state: "GA", units: Array.new(4) { Unit.new("operating") }, capacity_mw: BigDecimal("4530"),
      operators: [ "Southern Nuclear" ], owners: [ "Georgia Power", "Oglethorpe Power", "MEAG Power", "Dalton Utilities" ], **overrides)
  end

  test "a plant card names the town when a source does: City, ST (#225)" do
    assert_equal "Power plant · Waynesboro, GA", LinkCard.for_plant(vogtle(city: "Waynesboro")).label
    assert_equal "Power plant · Georgia", LinkCard.for_plant(vogtle(city: nil)).label, "no town: the state's full name"
    assert_equal "Power plant · Waynesboro", LinkCard.for_plant(vogtle(city: "Waynesboro", state: nil)).label
  end

  def name_lines(name) = LinkCard.new(name:, label: "Reactor designer").send(:name_lines)

  def name_width(line, size) = LinkCard::Font.width(line, font: :display, size:, tracking: -0.018)

  test "the name takes the largest step at which it fits two lines, as written, not in capitals" do
    assert_equal [ 168, [ "Constellation" ] ], name_lines("Constellation")
    assert_equal [ 168, [ "Kairos Power" ] ], name_lines("Kairos Power")
    assert_equal [ 82, [ "Holtec Decommissioning", "International" ] ], name_lines("Holtec Decommissioning International")
  end

  test "two lines are as even as they can be, and keep 24px clear above and below" do
    size, lines = name_lines("Florida Power & Light Co.")
    assert_equal [ 118, [ "Florida Power", "& Light Co." ] ], [ size, lines ], "140 fits the width but not the height"

    assert_equal [ "Power plant owners", "and operators" ], name_lines("Power plant owners and operators").last
  end

  test "a plant's name starts at 160, with two lines of facts under it" do
    assert_equal [ 160, [ "Plant Vogtle" ] ], LinkCard.for_plant(vogtle).send(:name_lines)
  end

  test "a name too long even at the smallest step ends its second line with '…' at a word" do
    size, lines = name_lines("A Name So Extraordinarily Long That It Cannot Possibly Fit On Two Lines At Any Of The Sizes")

    assert_equal 82, size
    assert_equal 2, lines.size
    assert_match(/\w…\z/, lines.last)
    lines.each { |line| assert_operator name_width(line, size), :<=, LinkCard::TEXT_WIDTH }
  end

  test "a plant card: type and state, role line with '+N', reactors and capacity as the page shows them" do
    card = LinkCard.for_plant(vogtle)

    assert_equal "Power plant · Georgia", card.label
    assert_equal "Operated by Southern Nuclear · Owned by Georgia Power + 3", card.role_text
    assert_equal "4 operating reactors · 4,530 MWe", card.facts
    assert_equal [ "site-plant", LinkCard::INK ], [ card.icon, card.icon_color ]
    assert_equal "Plant Vogtle: Power plant · Georgia. Operated by Southern Nuclear · Owned by Georgia Power, Oglethorpe Power, " \
      "MEAG Power and Dalton Utilities. 4 operating reactors · 4,530 MWe.", card.alt
  end

  test "a role line too long even with one name each keeps its counts and shortens the longest name" do
    card = LinkCard.for_plant(vogtle(name: "Susquehanna", operators: [ "Susquehanna Nuclear, LLC" ],
      owners: [ "Talen Energy", "Allegheny Electric Cooperative" ]))

    assert_equal "Operated by Susquehanna Nuclear… · Owned by Talen Energy + 1", card.role_text
  end

  test "a plant with units of several statuses keeps each status whole on the image, or says it shorter" do
    dresden = LinkCard.for_plant(vogtle(name: "Dresden", units: [ Unit.new("operating"), Unit.new("operating"), Unit.new("decommissioning") ],
      capacity_mw: BigDecimal("1845")))

    assert_equal "2 operating reactors, 1 being decommissioned · 1,845 MWe", dresden.facts
    assert_equal "2 operating reactors, 1 being decommissioned", dresden.send(:facts_drawn), "the capacity goes, never part of a status"
    assert_includes dresden.alt, "2 operating reactors, 1 being decommissioned · 1,845 MWe."

    shut = LinkCard.for_plant(vogtle(units: [ Unit.new("shut_down"), Unit.new("decommissioning") ], capacity_mw: nil))
    assert_equal "2 reactors: 1 shut down, 1 being decommissioned", shut.send(:facts_drawn)

    mixed = LinkCard.for_plant(vogtle(units: %w[operating operating under_construction shut_down decommissioning].map { |status| Unit.new(status) }))
    assert_operator LinkCard::Font.width(mixed.facts.split(" · ").first, font: :text, size: 42), :>, LinkCard::TEXT_WIDTH
    assert_equal "5 reactors, 2 operating · 4,530 MWe", mixed.send(:facts_drawn), "statuses too long for the line: said shorter"
  end

  test "what isn't known is left off, never shown as 0 or blank" do
    card = LinkCard.for_plant(vogtle(facility_type: "fuel_facility", state: nil, units: [], capacity_mw: nil, operators: [], owners: [ "Orano" ]))
    assert_equal [ "Fuel plant", "Owned by Orano", nil ], [ card.label, card.role_text, card.facts ]

    bare = LinkCard.for_plant(vogtle(facility_type: nil, state: nil, units: [ Unit.new(nil) ], capacity_mw: nil, operators: [], owners: []))
    assert_equal [ nil, nil, "1 unit" ], [ bare.label, bare.role_text, bare.facts ]
    assert_equal "Plant Vogtle. 1 unit.", bare.alt
  end

  # Stands in for CompanyProfile: only what for_company reads.
  Company = Struct.new(:name, :hq_city, :hq_state, :shown_roles, :plant_links, :deals, :category, keyword_init: true) do
    def signed_deals = deals
  end
  Link = Struct.new(:relationship_type, :facility, :started_on, :ended_on, :ownership_pct)

  def link(type, started_on: nil, ended_on: nil) = Link.new(type, Facility.new(name: "Site #{rand}", facility_type: "power_reactor"), started_on, ended_on)

  def kairos(**overrides)
    # Its roles sorted by name put "Molten salt coolant" first; the label still leads with the category's role (Design's QA).
    Company.new(name: "Kairos Power", hq_city: "Alameda", hq_state: "CA",
      shown_roles: [ Role.new(key: "molten_salt_coolant", name: "Molten salt coolant"), Role.new(key: "reactor_vendor", name: "Reactor vendor") ]
        .map { |role| Struct.new(:role).new(role) },
      plant_links: [ link("operates"), link("owns"), link("owns") ], deals: Array.new(3), category: Category.find("reactor-developers"), **overrides)
  end

  test "a company card doesn't say it operates a plant that isn't operating (Holtec's Palisades)" do
    idle = Link.new("operates", Facility.new(name: "Palisades", status: "not_operating", facility_type: "power_reactor"), nil, nil)
    card = LinkCard.for_company(kairos(plant_links: [ idle, link("owns") ]))
    assert_equal "Owns 1 plant · 3 deals", card.facts
  end

  test "'Owns' says stakes only when a link is a part share, and a planned site isn't counted (DQ: Energy Northwest, Commonwealth Fusion)" do
    part = Link.new("owns", Facility.new(name: "Shared", facility_type: "power_reactor"), nil, nil, 40)
    assert_equal "Owns stakes in 2 plants · 3 deals", LinkCard.for_company(kairos(plant_links: [ part, link("owns") ])).facts
    whole = Link.new("owns", Facility.new(name: "Whole", facility_type: "power_reactor"), nil, nil, 100)
    assert_equal "Owns 1 plant · 3 deals", LinkCard.for_company(kairos(plant_links: [ whole ])).facts
    planned = Link.new("owns", Facility.new(name: "Fall Line", status: "planned"), nil, nil, nil)
    assert_equal "3 deals", LinkCard.for_company(kairos(plant_links: [ planned ])).facts, "a planned site isn't counted"
  end

  test "a unit with no status of a planned site isn't counted on the card (Copilot)" do
    unit = Link.new("owns", Facility.new(name: "Unit 1", parent: Facility.new(name: "Site", status: "planned")), nil, nil, nil)
    assert_equal "3 deals", LinkCard.for_company(kairos(plant_links: [ unit ])).facts
  end

  test "the footer says 'site', not 'plant', unless every one is a power plant (Westinghouse's fuel facility; DQ)" do
    fuel = Link.new("operates", Facility.new(name: "Fuel plant", facility_type: "fuel_facility", status: "operating"), nil, nil, nil)
    assert_equal "Operates 1 site · 3 deals", LinkCard.for_company(kairos(plant_links: [ fuel ])).facts
    mixed = [ fuel, Link.new("operates", Facility.new(name: "Reactor", facility_type: "power_reactor", status: "operating"), nil, nil, nil) ]
    assert_equal "Operates 2 sites · 3 deals", LinkCard.for_company(kairos(plant_links: mixed)).facts
  end

  test "a company card: role and HQ, then up to two facts in order" do
    profile = kairos

    card = LinkCard.for_company(profile)

    assert_equal [ "Reactor designer · Alameda, CA", "Operates 1 plant · Owns 2 plants" ], [ card.label, card.facts ]
    assert_equal [ "bucket-reactor-developers", LinkCard::CATEGORY_COLORS["reactor-developers"] ], [ card.icon, card.icon_color ]

    profile.category = nil
    assert_equal "Molten salt coolant · Alameda, CA", LinkCard.for_company(profile).label, "no category: its first role"
    assert_nil LinkCard.for_company(profile).icon, "no category: no icon"

    # In Power plant owners and operators through an operating plant it owns, not a role:
    # the bucket names it, never a role from a bucket it's excluded from.
    profile.category = Category.find("utilities")
    assert_equal "Power plant owners and operators · Alameda, CA", LinkCard.for_company(profile).label
  end

  test "the facts line drops a whole fact rather than cut one, as drawn" do
    facts = [ "Operates 12 plants", "Owns stakes in 24 plants", "112 signed supply deals" ]
    card = LinkCard.new(name: "Kairos Power", facts: facts.join(" · "))

    assert_equal facts.first(2).join(" · "), card.send(:facts_drawn)
    assert_includes card.alt, "112 signed supply deals", "every fact, for the alt text"
    assert_equal "4 operating reactors · 4,530 MWe", LinkCard.for_plant(vogtle).send(:facts_drawn)
  end

  test "a company's HQ shows only when its page shows it (a source backs it)" do
    assert_equal "Reactor designer", LinkCard.for_company(kairos(hq_city: nil, hq_state: nil)).label
  end

  test "an unsourced company's country doesn't leak into its card: no source, no location (#733)" do
    org = Organization.create!(name: "Unsourced Abroad", slug: "unsourced-abroad", country_code: "FR", verification_status: "verified", verified_by: "human:tosin")
    assert_not_includes LinkCard.for_company(CompanyProfile.new(org)).label.to_s, "France"
  end

  test "a company's plant counts are in the present tense: only links in effect today" do
    links = [ link("operates", started_on: 1.year.from_now.to_date), link("operates", ended_on: Date.current), link("owns", ended_on: 1.day.from_now.to_date),
      link("owns", started_on: Date.current) ]

    assert_equal "Owns 2 plants · 3 deals", LinkCard.for_company(kairos(plant_links: links)).facts
  end

  test "a name that's one word too wide for a line is cut, with no empty second line" do
    size, lines = name_lines("A" * 40)

    assert_equal [ 82, 1 ], [ size, lines.size ]
    assert lines.first.end_with?("…")
    assert_operator name_width(lines.first, 82), :<=, LinkCard::TEXT_WIDTH
  end

  test "a role line with long names on both sides shortens them in turn and keeps both counts" do
    card = LinkCard.for_plant(vogtle(operators: [ "GE Vernova Hitachi Nuclear Energy", "Another Operator" ],
      owners: [ "Old Dominion Electric Cooperative", "Another Owner" ]))

    assert_match(/\AOperated by .+ \+ 1 · Owned by .+ \+ 1\z/, card.role_text)
    assert_operator LinkCard::Font.width(card.role_text, font: :text, size: 36), :<=, LinkCard::TEXT_WIDTH

    # Both down to one long word and still too wide: letters go, the counts stay.
    card = LinkCard.for_plant(vogtle(operators: [ "EnergySolutions Government Group", "Another Operator" ],
      owners: [ "EnergySolutions Waste Management", "Another Owner" ]))
    assert_match(/\AOperated by Energy\S*… \+ 1 · Owned by Energy\S*… \+ 1\z/, card.role_text)
    assert_operator LinkCard::Font.width(card.role_text, font: :text, size: 36), :<=, LinkCard::TEXT_WIDTH
  end

  test "a category card counts what the category lists" do
    assert_equal "11 companies", LinkCard.for_category(Category.find("reactor-developers"), 11).facts
    assert_equal "1 plant or site", LinkCard.for_category(Category.find("plants"), 1).facts
    assert_equal "88 plants and sites", LinkCard.for_category(Category.find("plants"), 88).facts
  end

  test "the default card: the tagline as Tosin wrote it, with no label or icon" do
    card = LinkCard.default

    assert_equal [ 102, [ "Who’s behind the", "Nuclear Supply Chain" ] ], card.send(:name_lines)
    assert_equal "Who's behind the Nuclear Supply Chain", card.alt
    assert_equal [ nil, nil, "Companies · plants and sites · deals" ], [ card.label, card.icon, card.facts ]
  end

  test "a card's colours are the light theme's tokens, one for each category's icon" do
    light = Rails.root.join("app/assets/tailwind/design_system/tokens.css").read.split("@media (prefers-color-scheme: dark)").first
    tokens = light.scan(/--nd-cat-([a-z-]+): (#\h{6});/).to_h

    assert_equal tokens, LinkCard::CATEGORY_COLORS
    assert_equal Category.buckets.map(&:key).sort, tokens.keys.sort
    assert_includes light, "--nd-ink: #{LinkCard::INK};"
    assert_includes light, "--nd-ink-muted: #{LinkCard::MUTED};"
  end

  test "every category's icon is drawn in its colour; a site that isn't a power plant has its own icon" do
    Category.all.each do |category|
      card = LinkCard.for_category(category, 5)
      assert_includes card.svg, %(color="#{category.plants ? LinkCard::INK : LinkCard::CATEGORY_COLORS.fetch(category.key)}")
    end
    assert_equal "site-fuel", LinkCard.for_plant(vogtle(facility_type: "fuel_facility")).icon
    assert_equal "site-plant", LinkCard.for_plant(vogtle(status: "decommissioning")).icon, "a power plant keeps the plain plant"
  end

  test "text is measured with the font's kerning, at the size a page would draw it" do
    style = { font: :display, size: 100 }
    apart = LinkCard::Font.width("V", **style) + LinkCard::Font.width("o", **style)

    assert_in_delta 0.08 * 117, apart - LinkCard::Font.width("Vo", **style), 0.01, "80 thousandths of an em, times the site's 117%"
    assert_equal 48, LinkCard::Font.line_height(font: :text, size: 42)
  end

  test "the digest changes when anything drawn changes, and only then" do
    assert_equal LinkCard.for_plant(vogtle).digest, LinkCard.for_plant(vogtle).digest
    assert_not_equal LinkCard.for_plant(vogtle).digest, LinkCard.for_plant(vogtle(capacity_mw: BigDecimal("4536"))).digest
    assert_match(/\A\h{16}\z/, LinkCard.default.digest)
  end

  test "a card is outlines, not text, and rasterizes to a 1200×630 PNG" do
    card = LinkCard.for_plant(vogtle)

    assert_no_match(/<text/, card.svg)
    image = Vips::Image.new_from_buffer(card.png, "")
    assert_equal [ 1200, 630 ], [ image.width, image.height ]
  end
end
