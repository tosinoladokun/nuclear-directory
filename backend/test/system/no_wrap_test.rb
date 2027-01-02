require "application_system_test_case"
require_relative "../support/directory_builders"

# Tosin's rule (DESIGN.md, #365): text in a box, chip, button or list row
# never wraps or hyphenates, and a source number never starts a line on its
# own. Checked with the live site's problem cases at phone widths, since
# iOS renders a little wider than Chrome.
class NoWrapTest < ApplicationSystemTestCase
  include DirectoryBuilders

  # Capybara returns the script's value, so the file's comment lines go.
  AUDIT = File.readlines(File.expand_path("../support/no_wrap_audit.js", __dir__)).reject { |line| line.start_with?("//") }.join

  setup do
    services = role("reactor_services")
    utility = role("utility")
    @parent = cite!(company("Bernhard Capital Partners Management"))
    @allied = cite!(company("Allied Power Services Holdings", roles: [ services ], website: "https://www.alliedpowerservices.com",
      city: "Baton Rouge", state: "LA", description: "Company that provides maintenance, modification and staffing services to power plants, including nuclear plants."))
    cite!(link(@allied, "subsidiary_of", @parent))
    @plant = cite!(plant("Calvert Cliffs Nuclear Power Plant", facility_type: "power_reactor", status: "operating", city: "Lusby", state: "MD"))
    cite!(plant("Calvert Cliffs Unit 1", parent: @plant, status: "operating", reactor_type: "PWR", capacity_mw: 884))
    cite!(plant("Calvert Cliffs Unit 2", parent: @plant, status: "operating", reactor_type: "PWR", capacity_mw: 862))
    [ "Constellation Energy Generation", "Oglethorpe Power Corporation", "Southern Nuclear Operating Co., Inc.", "Municipal Electric Authority of Georgia" ]
      .each { |name| cite!(link(cite!(company(name, roles: [ utility ])), "owns", @plant)) }
    cite!(company("Dual Role Reactor Designer and Project Developer Holdings International", roles: [ role("reactor_vendor"), role("project_developer") ],
      description: "Company that designs a small modular reactor and develops the plants that will use it, in several states."))
    cite!(company("Metropolis Works Uranium Conversion Facility Operator LLC", roles: [ role("fuel") ],
      description: "Company that supplies uranium hexafluoride conversion services to nuclear power plants worldwide."))
  end

  PAGES = ->(test) { [ "/", "/companies", "/companies?category=reactor-developers", "/companies?category=reactor-developers&role=project_developer", "/companies?category=services", "/companies?category=plants",
    "/companies/#{test.instance_variable_get(:@allied).slug}", "/plants/#{test.instance_variable_get(:@plant).slug}" ] }

  test "the crawler page's one-word heading fits narrow phones (#271)" do
    [ 320, 360, 390, 1440 ].each do |width|
      resize_viewport(width, 800)
      visit bot_path
      assert page.evaluate_script("document.fonts.ready.then(() => document.documentElement.scrollWidth <= window.innerWidth)"), "no sideways scroll at #{width}"
      # Against the window, not the text column: this browser's 15px scrollbar takes room a phone's doesn't.
      right = page.evaluate_script("(() => { const text = document.createRange(); text.selectNodeContents(document.querySelector('h1')); return text.getBoundingClientRect().right })()")
      assert_operator right, :<=, width - 16, "the heading ends inside the page's margin at #{width}"
    end
    assert_equal "54px", page.evaluate_script("getComputedStyle(document.querySelector('h1')).fontSize"), "full size on desktop"
  end

  test "the footer's one-line text and the crawler page's Glance stay one line each from 760px up and on a phone (Design, #660)" do
    [ [ 760, 900 ], [ 1024, 800 ], [ 1440, 800 ], [ 390, 844 ] ].each do |width, height|
      resize_viewport(width, height)
      visit bot_path
      assert_empty page.evaluate_script(AUDIT), "no-wrap audit at #{width}"
      assert_equal [ "Pace, per site", "Visits per page", "Rules", "If blocked" ], all(".nd-glance dt").map(&:text)
      heights = page.evaluate_script("[...document.querySelectorAll('.nd-glance__fact')].map((f) => Math.round(f.getBoundingClientRect().height))")
      assert heights.all? { |h| h <= 52 }, "one value and one label each, no third line at #{width}: #{heights.inspect}"
    end
    resize_viewport(1440, 800)
    visit bot_path
    assert_equal "29px", page.evaluate_script("getComputedStyle(document.querySelector('.nd-info__summary')).lineHeight")
    assert_equal page.evaluate_script("getComputedStyle(document.querySelector('h1')).color"), page.evaluate_script("getComputedStyle(document.querySelector('.nd-info__summary')).color"), "the summary is in ink, the page's main point"
  end

  # #990: the About page's Dataset note, "DOI 10.5281/zenodo.23703377", is one unbreakable string; in a half-width cell at
  # 320 it ran past the card. It takes the full row now, whole and unclipped.
  test "every glance fact and note on the info pages stays inside its card, whole, from 320 up" do
    [ [ 320, 800 ], [ 375, 812 ], [ 390, 844 ], [ 1440, 900 ] ].each do |width, height|
      resize_viewport(width, height)
      [ about_path, data_path, api_docs_path, privacy_path, disclaimer_path, bot_path ].each do |path|
        visit path
        page.evaluate_async_script("document.fonts.ready.then(() => arguments[0](true))")
        outside = page.evaluate_script(<<~JS)
          [...document.querySelectorAll(".nd-glance dt, .nd-glance dd, .nd-glance__note")].filter((element) => {
            const card = element.closest(".nd-glance").getBoundingClientRect(), range = document.createRange()
            range.selectNodeContents(element)
            const text = range.getBoundingClientRect()
            return text.right > card.right + 0.5 || text.left < card.left - 0.5
          }).map((element) => element.textContent.trim())
        JS
        assert_empty outside, "at #{width}, #{path}: every fact inside its card"
      end
      visit about_path
      assert_selector ".nd-glance__note", text: "DOI 10.5281/zenodo.23703377"
      # Design (#993): the pairs fill their rows on a phone, and the fact with a note closes the card.
      assert_equal [ "Covers", "Sources", "Data licence", "Code licence", "Dataset" ], all(".nd-glance dt").map { |dt| dt.text.sub(/DOI.*/, "").strip }
    end
  end

  # #1111: where the full name doesn't fit the row, the record's short name shows, so no owner's name is cut.
  test "an owner with a short name is never cut on a plant page, with a share bar or without" do
    utility = Role.find_by!(key: "utility")
    site = cite!(plant("Zephyr Point", facility_type: "power_reactor", status: "operating", city: "Somewhere", state: "TX"))
    { "Massachusetts Municipal Wholesale Electric" => "MMWEC", "Los Angeles Department of Water & Power" => "LADWP", "Old Dominion Electric Coop Inc" => "ODEC", "Tennessee Valley Authority" => "TVA" }.each do |name, short|
      owner = cite!(company(name, roles: [ utility ], short_name: short))
      cite!(link(owner, "owns", site)).update!(ownership_pct: 25)
    end
    names = -> { page.evaluate_script("[...document.querySelectorAll('.nd-partygroup .nd-crow__name')].map((name) => [ name.innerText, name.scrollWidth > name.clientWidth ])") }
    [ 320, 360, 374, 375, 390, 640, 768, 1023, 1024, 1144, 1200, 1279, 1280, 1440 ].each do |width|
      resize_viewport(width, 900)
      visit plant_path(slug: site.slug)
      page.evaluate_async_script("document.fonts.ready.then(() => arguments[0](true))")
      assert_equal 4, names.call.size
      assert_empty names.call.select(&:last), "at #{width}"
      assert_includes names.call.map(&:first), (width < 375 ? "TVA" : "Tennessee Valley Authority"), "at #{width}"
      assert_includes names.call.map(&:first), (width.in?(768..1023) || width >= 1280 ? "Los Angeles Department of Water & Power" : "LADWP"), "at #{width}"
    end
    assert_selector ".nd-crow__share", count: 4
  end

  test "on a touch phone the footer links are 44px tall and their tap areas never overlap (the credit moved to About, #660)" do
    resize_viewport(390, 844)
    page.driver.browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: true, maxTouchPoints: 5)
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [ { name: "any-pointer", value: "coarse" }, { name: "pointer", value: "coarse" } ])
    visit root_path
    heights = page.evaluate_script("[...document.querySelectorAll('.nd-footer__links a')].map((a) => Math.round(a.getBoundingClientRect().height))")
    assert_operator heights.size, :>=, 5
    assert heights.all? { |height| height >= 43 }, "every footer link is a 44px tap target: #{heights.inspect}"
    apart = page.evaluate_script("(() => { const rects = [...document.querySelectorAll('.nd-footer__links a')].map((a) => a.getBoundingClientRect()); return rects.every((a, i) => rects.every((b, j) => i === j || a.right <= b.left + 1 || b.right <= a.left + 1 || a.bottom <= b.top + 1 || b.bottom <= a.top + 1)) })()")
    assert apart, "tap areas of the footer links never overlap"
    assert_no_selector ".nd-footer__credit"
    assert_empty page.evaluate_script(AUDIT)
  ensure
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [])
    page.driver.browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: false)
  end

  [ [ 360, 800 ], [ 390, 844 ] ].each do |width, height|
    test "nothing wraps and no source number stands alone at #{width}" do
      resize_viewport(width, height)
      problems = PAGES.call(self).flat_map do |path|
        visit path
        page.evaluate_script(AUDIT).map { |problem| "#{path}: #{problem}" }
      end

      assert_empty problems, problems.join("\n")
    end
  end
end
