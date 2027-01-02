require "test_helper"

# The link-preview cards (#245), in the site's look (Design's spec, approved by Tosin 28 Dec 2026).
class LinkCardTest < ActiveSupport::TestCase
  # Stands in for PlantProfile: only what for_plant reads.
  Plant = Struct.new(:name, :status, :facility_type, :city, :state, keyword_init: true)

  def vogtle(**overrides) = Plant.new(name: "Plant Vogtle", facility_type: "power_reactor", state: "GA", **overrides)

  test "a plant card names the town when a source does: City, ST (#225)" do
    assert_equal "Power plant · Waynesboro, GA", LinkCard.for_plant(vogtle(city: "Waynesboro")).line
    assert_equal "Power plant · Georgia", LinkCard.for_plant(vogtle(city: nil)).line, "no town: the state's full name"
    assert_equal "Power plant · Waynesboro", LinkCard.for_plant(vogtle(city: "Waynesboro", state: nil)).line
  end

  def name_lines(name) = LinkCard.new(name:, line: "Reactor designer").send(:name_lines)

  def name_width(line, size) = LinkCard::Font.width(line, font: :display, size:, tracking: -0.018)

  test "the name takes the largest step at which it fits two lines, as written, not in capitals" do
    assert_equal [ 168, [ "Constellation" ] ], name_lines("Constellation")
    assert_equal [ 168, [ "Kairos Power" ] ], name_lines("Kairos Power")
    assert_equal [ 82, [ "Holtec Decommissioning", "International" ] ], name_lines("Holtec Decommissioning International")
  end

  test "two lines are as even as they can be" do
    assert_equal [ 100, [ "Power plant owners", "and operators" ] ], name_lines("Power plant owners and operators")
    assert_equal [ "Florida Power", "& Light Co." ], name_lines("Florida Power & Light Co.").last
  end

  test "two lines keep 22px clear above and below, so under a line they never take the largest step" do
    assert_equal [ 140, [ "Centrus Energy" ] ], name_lines("Centrus Energy"), "two lines at 168 would crowd the line above"
    assert_equal [ 140, [ "Florida Power", "& Light Co." ] ], name_lines("Florida Power & Light Co.")
  end

  test "a name with no line over it takes two lines at 140, as one with a line does" do
    assert_equal [ 140, [ "Centrus Energy" ] ], LinkCard.new(name: "Centrus Energy").send(:name_lines)
    assert_equal 140, LinkCard.new(name: "Energy Northwest").send(:name_lines).first
  end

  test "a tail on the first line clears a tall letter under it" do
    require "vips"
    [ "Energy Northwest", "Susquehanna Nuclear, LLC", "University of Missouri/Columbia", "University of Illinois, Urbana-Champaign" ].each do |name|
      svg = LinkCard.new(name:).svg
      first, second = svg.scan(%r{<g fill.*?</g>}).map do |line|
        Vips.block("VipsForeignLoadSvgBuffer", false)
        Vips::Image.svgload_buffer(%(<svg xmlns="http://www.w3.org/2000/svg" width="1200" height="630">#{line}</svg>)).extract_band(3) > 127 # the letters, without their soft edges
      end
      # The first line's ink grown by 4px on each side still misses the second's.
      near = first.dilate(Vips::Image.new_from_array(Array.new(9) { Array.new(9, 255) }))
      assert_equal 0, (near & second).max, name
    end
  end

  test "a name too long for two lines at the smallest step gets a third, and is cut with '…' only past that" do
    assert_equal [ 82, [ "Oyster Creek", "Environmental", "Protection, LLC (OCEP)" ] ], name_lines("Oyster Creek Environmental Protection, LLC (OCEP)")

    size, lines = name_lines("A Name So Extraordinarily Long That It Cannot Possibly Fit On Three Lines At Any Of The Sizes, However Small")
    assert_equal [ 82, 3 ], [ size, lines.size ]
    assert_match(/\w…\z/, lines.last)
    lines.each { |line| assert_operator name_width(line, size), :<=, LinkCard::TEXT_WIDTH }
  end

  test "a plant card says its name, type and place, and nothing else" do
    card = LinkCard.for_plant(vogtle(city: "Waynesboro"))

    assert_equal [ "Plant Vogtle", "Power plant · Waynesboro, GA" ], [ card.name, card.line ]
    assert_equal [ "site-plant", LinkCard::INK ], [ card.icon, card.icon_color ]
    assert_equal "Plant Vogtle: Power plant · Waynesboro, GA.", card.alt
  end

  test "what isn't known is left off, and an icon never stands alone" do
    assert_equal "Fuel plant", LinkCard.for_plant(vogtle(facility_type: "fuel_facility", state: nil)).line

    bare = LinkCard.for_plant(vogtle(facility_type: nil, state: nil))
    assert_equal [ nil, nil, "Plant Vogtle." ], [ bare.line, bare.icon, bare.alt ]
    assert_no_match(/<svg x=/, bare.svg)
  end

  # Stands in for CompanyProfile: only what for_company reads.
  Company = Struct.new(:name, :hq_city, :hq_state, :shown_roles, :category, keyword_init: true)

  def kairos(**overrides)
    # Its roles sorted by name put "Molten salt coolant" first; the line still leads with the category's role (Design's QA).
    Company.new(name: "Kairos Power", hq_city: "Alameda", hq_state: "CA",
      shown_roles: [ Role.new(key: "molten_salt_coolant", name: "Molten salt coolant"), Role.new(key: "reactor_vendor", name: "Reactor vendor") ]
        .map { |role| Struct.new(:role).new(role) },
      category: Category.find("reactor-developers"), **overrides)
  end

  test "a company card says its name, role and HQ, and nothing else" do
    profile = kairos

    card = LinkCard.for_company(profile)

    assert_equal [ "Kairos Power", "Reactor designer · Alameda, CA" ], [ card.name, card.line ]
    assert_equal "Kairos Power: Reactor designer · Alameda, CA.", card.alt
    assert_equal [ "bucket-reactor-developers", LinkCard::CATEGORY_COLORS["reactor-developers"] ], [ card.icon, card.icon_color ]

    profile.category = nil
    assert_equal "Molten salt coolant · Alameda, CA", LinkCard.for_company(profile).line, "no category: its first role"
    assert_nil LinkCard.for_company(profile).icon, "no category: no icon"

    # In Power plant owners and operators through an operating plant it owns, not a role:
    # the bucket names it, never a role from a bucket it's excluded from.
    profile.category = Category.find("utilities")
    assert_equal "Power plant owners and operators · Alameda, CA", LinkCard.for_company(profile).line
  end

  test "a company's HQ shows only when its page shows it (a source backs it)" do
    assert_equal "Reactor designer", LinkCard.for_company(kairos(hq_city: nil, hq_state: nil)).line
  end

  test "an unsourced company's country doesn't leak into its card: no source, no location (#733)" do
    org = Organization.create!(name: "Unsourced Abroad", slug: "unsourced-abroad", country_code: "FR", verification_status: "verified", verified_by: "human:tosin")
    assert_not_includes LinkCard.for_company(CompanyProfile.new(org)).line.to_s, "France"
  end

  test "a name that's one word too wide for a line is cut, with no empty second line" do
    size, lines = name_lines("A" * 40)

    assert_equal [ 82, 1 ], [ size, lines.size ]
    assert lines.first.end_with?("…")
    assert_operator name_width(lines.first, 82), :<=, LinkCard::TEXT_WIDTH
  end

  test "a category card counts what the category lists" do
    assert_equal "11 companies", LinkCard.for_category(Category.find("reactor-developers"), 11).line
    assert_equal "1 plant or site", LinkCard.for_category(Category.find("plants"), 1).line
    assert_equal "88 plants and sites", LinkCard.for_category(Category.find("plants"), 88).line
  end

  test "the default card: the tagline as Tosin wrote it, with no line or icon" do
    card = LinkCard.default

    assert_equal [ 102, [ "Who’s behind the", "Nuclear Supply Chain" ] ], card.send(:name_lines)
    assert_equal "Who's behind the Nuclear Supply Chain", card.alt
    assert_equal [ nil, nil ], [ card.line, card.icon ]
  end

  test "a card's colours are the light theme's tokens, one for each category's icon" do
    light = Rails.root.join("app/assets/tailwind/design_system/tokens.css").read.split("@media (prefers-color-scheme: dark)").first
    tokens = light.scan(/--nd-cat-([a-z-]+): (#\h{6});/).to_h

    assert_equal tokens, LinkCard::CATEGORY_COLORS
    assert_equal Category.buckets.map(&:key).sort, tokens.keys.sort
    assert_includes light, "--nd-ink: #{LinkCard::INK};"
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
  end

  test "the digest changes when anything drawn changes, and only then" do
    assert_equal LinkCard.for_plant(vogtle).digest, LinkCard.for_plant(vogtle).digest
    assert_not_equal LinkCard.for_plant(vogtle).digest, LinkCard.for_plant(vogtle(city: "Waynesboro")).digest
    assert_match(/\A\h{16}\z/, LinkCard.default.digest)
  end

  test "a card is outlines, not text, and rasterizes to a 1200×630 PNG" do
    card = LinkCard.for_plant(vogtle)

    assert_no_match(/<text/, card.svg)
    image = Vips::Image.new_from_buffer(card.png, "")
    assert_equal [ 1200, 630 ], [ image.width, image.height ]
  end
end
