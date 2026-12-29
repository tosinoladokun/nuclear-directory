require "application_system_test_case"
require_relative "../support/directory_builders"

# Instant search in the browser (#696): filtering the compact index on every keystroke, no /search request.
class InstantIndexTest < ApplicationSystemTestCase
  include DirectoryBuilders

  # Backend's index (SearchIndex, #698), as the browser gets it.
  INDEX = {
    v: "abc",
    tags: [ { s: "smr", n: "Small modular reactors", a: [ "small modular", "haleu" ], c: 7, i: "bucket-fuel", b: "nd-bucket--fuel" }, { s: "fusion", n: "Fusion", a: [], c: 3, i: "bucket-fuel" } ],
    icons: { "bucket-reactor-developers" => "<svg viewBox='0 0 1 1'></svg>", "bucket-fuel" => "<svg viewBox='0 0 1 1'></svg>", "site-plant" => "<svg viewBox='0 0 1 1'></svg>" },
    items: [
      { k: "c", s: "holtec-international", n: "Holtec International", sn: "Holtec", a: [ "Holtec Intl" ], d: "Builds casks and small modular reactors.", m: "Reactor developer · Camden, NJ", i: "bucket-reactor-developers", b: "nd-bucket--reactor-developers", c: 9 },
      { k: "c", s: "oklo", n: "Oklo", a: [ "Oklo Inc" ], d: "Develops advanced fission power plants.", m: "Reactor developer · Santa Clara, CA", i: "bucket-reactor-developers", b: "nd-bucket--reactor-developers", c: 4 },
      { k: "c", s: "centrus-energy", n: "Centrus Energy", sn: "Centrus", a: [ "LEU supplier" ], d: "Enrichment company.", m: "Enrichment · Bethesda, MD", i: "bucket-fuel", b: "nd-bucket--fuel", c: 3 },
      { k: "c", s: "nuscale-power", n: "NuScale Power", sn: "NuScale", x: [ "SMR" ], d: "Small modular reactor designer.", m: "Reactor developer · Portland, OR", i: "bucket-reactor-developers", b: "nd-bucket--reactor-developers", c: 2 },
      { k: "p", s: "davis-besse", n: "Davis-Besse Nuclear Power Station", x: [ "05000346", "EIA 6149" ], m: "Power plant · Oak Harbor, OH", i: "site-plant", c: 1 },
      { k: "p", s: "browns-ferry-nuclear-plant", n: "Browns Ferry Nuclear Plant", a: [ "Wheeler Unit 1", "Browns Ferry 1", "Browns Ferry 2", "BF-2", "Browns Ferry 10" ], x: [ "05000259", "05000260" ],
        o: 1, u: [ [ "browns-ferry-1", "Browns Ferry 1", "Wheeler Unit 1", "05000259" ], [ "browns-ferry-2", "Browns Ferry 2", "BF-2", "05000260" ], [ "browns-ferry-10", "Browns Ferry 10" ] ],
        m: "Power reactor · Athens, AL", i: "site-plant", c: 1 },
      { k: "p", s: "plant-vogtle", n: "Plant Vogtle", a: [ "Plant Vogtle Units 3 & 4", "Vogtle 3", "Vogtle 4" ], o: 1,
        u: [ [ "vogtle-3", "Vogtle 3" ], [ "vogtle-4", "Vogtle 4" ] ], m: "Power reactor · Waynesboro, GA", i: "site-plant", c: 1 }
    ]
  }.freeze
  def stub_index(delay: 0)
    page.execute_script(<<~JS)
      window.__requests = []
      const real = window.fetch
      window.fetch = (url, options) => {
        window.__requests.push(String(url))
        if (String(url).includes("/search/index.json")) return new Promise((resolve) => setTimeout(() => resolve(new Response(#{INDEX.to_json.to_json}, { headers: { "Content-Type": "application/json" } })), #{delay}))
        return real(url, options)
      }
    JS
  end

  # The server search answers late, after the index: its HTML must not replace the local results.
  def stub_slow_server(delay: 2000)
    page.execute_script(<<~JS)
      const before = window.fetch
      window.fetch = (url, options) => {
        if (String(url).includes("/search?q=")) {
          window.__requests.push(String(url))
          return new Promise((resolve) => setTimeout(() => {
            const response = new Response('<turbo-frame id="search-large-frame"><div class="nd-instant" data-instant-search-count="1">STALE SERVER ANSWER</div></turbo-frame>', { headers: { "Content-Type": "text/html" } })
            Object.defineProperty(response, "url", { value: new URL(String(url), location.origin).href })
            resolve(response)
          }, #{delay}))
        }
        return before(url, options)
      }
    JS
  end

  # The server search fails late (after the index): that must not dismiss the local results.
  def stub_failing_server(delay: 1500)
    page.execute_script(<<~JS)
      const before = window.fetch
      window.fetch = (url, options) => {
        if (String(url).includes("/search?q=")) {
          window.__requests.push(String(url))
          return new Promise((_, reject) => setTimeout(() => reject(new TypeError("Failed to fetch")), #{delay}))
        }
        return before(url, options)
      }
    JS
  end

  def requests = page.evaluate_script("window.__requests")

  test "typing filters the index in the browser: aliases, grouped results, close spellings, Enter goes to the full results" do
    visit root_path
    stub_index
    field = find("input[type=search]")
    field.click
    eventually { requests.any? { |url| url.include?("/search/index.json") } }

    field.send_keys("oklo inc")
    assert_selector ".nd-instant__row", text: "Oklo", wait: 10
    assert_selector ".nd-instant__group", text: /companies/i

    find("input[type=search]").send_keys([ :control, "a" ], :backspace)
    field.send_keys("holtec intl")
    assert_selector ".nd-instant__row b", text: "Holtec International"

    find("input[type=search]").send_keys([ :control, "a" ], :backspace)
    field.send_keys("browns")
    assert_selector ".nd-instant__group", text: /plants and sites/i
    assert_selector ".nd-instant__row", text: "Athens, AL"

    find("input[type=search]").send_keys([ :control, "a" ], :backspace)
    field.send_keys("browns fery")
    assert_selector ".nd-instant__note", text: "No exact match"
    assert_selector ".nd-instant__row b", text: "Browns Ferry Nuclear Plant"

    assert_not requests.any? { |url| url.include?("/search?q=") }, "no request per keystroke: #{requests.inspect}"

    find("input[type=search]").send_keys([ :control, "a" ], :backspace)
    field.send_keys("centrus")
    assert_selector ".nd-instant__all", text: "All results for “centrus”"
    field.send_keys(:enter)
    assert_current_path(/\/companies\?.*q=centrus/)
  end

  test "IDs find their record, and topic words jump to the tag page" do
    visit root_path
    stub_index
    field = find("input[type=search]")
    field.send_keys("05000346")
    assert_selector ".nd-instant__row b", text: "Davis-Besse Nuclear Power Station", wait: 10

    field.send_keys([ :control, "a" ], :backspace)
    field.send_keys("50-346")
    assert_selector ".nd-instant__row b", text: "Davis-Besse Nuclear Power Station", wait: 10

    field.send_keys([ :control, "a" ], :backspace)
    field.send_keys("smr")
    assert_selector ".nd-instant__group", text: /topics/i
    assert_selector ".nd-instant__row b", text: "NuScale Power"
    assert_selector ".nd-instant__row .nd-catsq.nd-bucket--fuel", text: "", wait: 5
    find(".nd-instant__row", text: "Small modular reactors").click
    assert_current_path(/\/companies\?tag=smr/)
  end

  test "a search for one unit opens the plant's page at that unit, its row shaded; one for the plant opens the top (#136)" do
    site = cite!(plant("Browns Ferry Nuclear Plant", slug: "browns-ferry-nuclear-plant", facility_type: "power_reactor", status: "operating"))
    cite!(plant("Browns Ferry 1", slug: "browns-ferry-1", parent: site, status: "operating"))
    cite!(plant("Browns Ferry 2", slug: "browns-ferry-2", parent: site, status: "operating"))
    visit root_path
    stub_index
    field = find("input[type=search]")
    { "browns ferry" => "", "browns ferry 1" => "#unit-browns-ferry-1", "browns ferry 10" => "#unit-browns-ferry-10", "50-260" => "#unit-browns-ferry-2",
      "browns ferry unit" => nil, "wheeler unit 1" => "", "bf-2" => "#unit-browns-ferry-2" }.each do |text, anchor|
      field.send_keys([ :control, "a" ], :backspace)
      field.send_keys(text)
      if anchor
        assert_selector ".nd-instant__row[href='/plants/browns-ferry-nuclear-plant#{anchor}']", wait: 10
      else
        assert_no_selector ".nd-instant__row[href*='#unit-']"
      end
    end
    # The word "unit" says nothing before a number, and a plant name covering several units doesn't hide one of them.
    { "vogtle unit 3" => "plant-vogtle#unit-vogtle-3", "vogtle 3" => "plant-vogtle#unit-vogtle-3", "vogtle" => "plant-vogtle",
      "vogtle units 3 & 4" => "plant-vogtle", "browns ferry unit 2" => "browns-ferry-nuclear-plant#unit-browns-ferry-2" }.each do |text, path|
      field.send_keys([ :control, "a" ], :backspace)
      field.send_keys(text)
      assert_selector ".nd-instant__row[href='/plants/#{path}']", wait: 10
    end
    find(".nd-instant__row[href*='#unit-browns-ferry-2']").click
    assert_selector "tr#unit-browns-ferry-2:target", wait: 10
    shade = page.evaluate_script("['browns-ferry-1', 'browns-ferry-2'].map((unit) => getComputedStyle(document.querySelector(`#unit-${unit} th`)).backgroundColor)")
    assert_not_equal shade.first, shade.last, "the unit's row is shaded"
  end

  test "no results offers the correction form" do
    visit root_path
    stub_index
    find("input[type=search]").send_keys("zzzqqq")
    assert_selector ".nd-instant__empty", text: /No results for/
    assert_selector ".nd-instant__empty a[href*='corrections/new'][href*='A+missing+company'][rel=nofollow]", text: "Add a company"
    assert_equal "No results for “zzzqqq”. Add a company", find(".nd-instant__empty").text.squish
  end

  test "ranking: an exact or prefix name beats an alias, which beats a description match" do
    visit root_path
    stub_index
    field = find("input[type=search]")
    field.send_keys("energy")
    assert_selector ".nd-instant__row", wait: 10
    assert_equal "Centrus Energy", all(".nd-instant__row b").first.text

    field.send_keys([ :control, "a" ], :backspace)
    field.send_keys("reactors")
    assert_selector ".nd-instant__row b", text: "Holtec International", wait: 10
  end

  test "until the index is there, typing still searches on the server" do
    visit root_path
    stub_index(delay: 3000)
    field = find("input[type=search]")
    field.send_keys("zz")
    eventually { requests.any? { |url| url.include?("/search?q=zz") } }
    assert true
  end

  test "a slow /search answer that arrives after the index doesn't replace the local results" do
    visit root_path
    stub_index(delay: 500)
    stub_slow_server
    field = find("input[type=search]")
    field.send_keys("oklo")
    eventually { requests.any? { |url| url.include?("/search?q=oklo") } }
    assert_selector ".nd-instant__row b", text: "Oklo", wait: 10
    sleep 2.5
    assert_selector ".nd-instant__row b", text: "Oklo"
    assert_no_text "STALE SERVER ANSWER"
  end

  # #976: the server's answer passed Turbo's before-render check while the index was still loading, then the index arrived
  # in the repaint before Turbo swapped the frame, and the swap covered the local results (topics and all) for good.
  test "an index that arrives between Turbo's before-render check and the swap keeps the local results" do
    visit root_path
    page.execute_script(<<~JS)
      window.__requests = []
      const real = window.fetch
      window.fetch = (url, options) => {
        window.__requests.push(String(url))
        if (String(url).includes("/search/index.json")) return new Promise((resolve) => {
          window.__releaseIndex = () => resolve(new Response(#{INDEX.to_json.to_json}, { headers: { "Content-Type": "application/json" } }))
        })
        return real(url, options)
      }
      document.addEventListener("turbo:before-frame-render", () => window.__releaseIndex(), { once: true })
    JS
    stub_slow_server(delay: 100)
    field = find("input[type=search]")
    field.send_keys("oklo")
    assert_selector ".nd-instant__row b", text: "Oklo", wait: 10
    sleep 1
    assert_selector ".nd-instant__row b", text: "Oklo"
    assert_no_text "STALE SERVER ANSWER"
  end

  test "Escape on the server's results while the index is still loading keeps them closed" do
    visit root_path
    stub_index(delay: 2000)
    stub_slow_server(delay: 100)
    field = find("input[type=search]")
    field.send_keys("oklo")
    assert_selector ".nd-instant", text: "STALE SERVER ANSWER", wait: 10
    field.send_keys(:escape)
    assert_no_selector ".nd-instant", visible: true
    sleep 2.5
    assert_no_selector ".nd-instant__row", visible: true
    assert_equal "oklo", field.value

    field.send_keys(:backspace)
    assert_selector ".nd-instant__row b", text: "Oklo", wait: 10
  end

  test "a late failure of the fallback /search request doesn't dismiss the local results" do
    visit root_path
    stub_index(delay: 300)
    stub_failing_server
    field = find("input[type=search]")
    field.send_keys("oklo")
    assert_selector ".nd-instant__row b", text: "Oklo", wait: 10
    sleep 2.5
    assert_selector ".nd-instant__row b", text: "Oklo"
    assert_selector "#search-large-status", text: /result/, visible: :all
  end

  test "a failed index is tried again on the next page visit, not stuck for the whole session" do
    visit root_path
    page.execute_script("window.__requests = []; const real = window.fetch; window.fetch = (url, o) => { window.__requests.push(String(url)); return String(url).includes('/search/index.json') ? Promise.resolve(new Response('', { status: 404 })) : real(url, o) }")
    find("input[type=search]").send_keys("zz")
    eventually { requests.any? { |url| url.include?("/search/index.json") } }
    click_link "About", match: :first
    assert_current_path about_path
    find("input[type=search]").send_keys("zz")
    eventually { requests.count { |url| url.include?("/search/index.json") } == 2 }
    assert true
  end

  test "an exact topic hit is not followed by close names from other records" do
    visit root_path
    ms = page.evaluate_async_script(<<~JS)
      const done = arguments[arguments.length - 1]
      import("search_index").then(({ prepare, search }) => {
        const index = prepare({ icons: {}, tags: [{ s: "fusion", n: "Fusion", a: [], c: 3, i: "x" }], items: [{ k: "c", s: "fuzion-co", n: "Fuzion Co", m: "x", i: "k" }] })
        done(search(index, "fusion"))
      })
    JS
    assert_equal [ "fusion" ], ms["topics"].map { |tag| tag["s"] }
    assert_equal [], ms["companies"]
    assert_equal false, ms["fuzzy"]
  end

  test "an index that can't be fetched is tried once per page" do
    visit root_path
    page.execute_script("window.__requests = []; const real = window.fetch; window.fetch = (url, o) => { window.__requests.push(String(url)); return String(url).includes('/search/index.json') ? Promise.resolve(new Response('', { status: 404 })) : real(url, o) }")
    field = find("input[type=search]")
    field.send_keys("zz")
    sleep 0.5
    field.send_keys("zzz")
    sleep 0.5
    assert_equal 1, requests.count { |url| url.include?("/search/index.json") }
  end

  # The search controller's state and the search requests the page made, for a failure message.
  def search_state = page.evaluate_script(<<~JS)
    JSON.stringify({
      boxes: [...document.querySelectorAll("[data-controller~=instant-search]")].map((element) => {
        const search = Stimulus.getControllerForElementAndIdentifier(element, "instant-search")
        return search && { index: !!search.index, fetching: search.fetching, dismissed: search.dismissed, pending: search.pending,
          value: search.inputTarget.value, focused: search.inputTarget === document.activeElement }
      }),
      requests: performance.getEntriesByType("resource").filter((entry) => entry.name.includes("/search"))
        .map((entry) => [ entry.name.replace(location.origin, ""), Math.round(entry.startTime), Math.round(entry.duration), entry.responseStatus ])
    })
  JS

  test "against the real index endpoint, with no stub: a topic, a company and a plant show, with their icons" do
    smr = technology("smr", "Small modular reactor")
    cite!(company("Real Smr Co", techs: [ smr ], roles: [ role("reactor_vendor") ], description: "Designs small modular reactors."))
    cite!(plant("Real Smr Plant", facility_type: "power_reactor", status: "operating", city: "Athens", state: "AL"))
    visit root_path
    field = find("input[type=search]")
    field.send_keys("smr")
    begin
      assert_selector ".nd-instant__group", text: /topics/i, wait: 15
    rescue Minitest::Assertion => error
      # A rare CI failure (#976): the server's results showed and the index never took over. Say why, then fail.
      raise error, "#{error.message}\n#{search_state}"
    end
    assert_selector ".nd-instant__row b", text: "Small modular reactors"
    assert_selector ".nd-instant__row b", text: "Real Smr Co"
    assert_selector ".nd-instant__row .nd-catsq svg", minimum: 2

    field.send_keys([ :control, "a" ], :backspace)
    field.send_keys("real smr pl")
    assert_selector ".nd-instant__row b", text: "Real Smr Plant", wait: 10
    assert_selector ".nd-instant__row .nd-catsq svg.nd-ic--20"
  end

  # The close-spelling pass is the slow one (it compares every word). CI machines vary, so the bar is 250 ms.
  test "filtering 3,000 records takes a few milliseconds" do
    visit root_path
    ms = page.evaluate_async_script(<<~JS)
      const done = arguments[arguments.length - 1]
      import("search_index").then(({ prepare, search }) => {
        const make = (n) => ({ k: n % 4 ? "c" : "p", s: `slug-${n}`, n: `Company ${n} Energy Partners`, a: [`Alias ${n}`], d: "Develops nuclear things for the industry.", m: "x", i: "k" })
        const index = prepare({ icons: {}, items: Array.from({ length: 3000 }, (_, n) => make(n)) })
        const started = performance.now()
        ;["ene", "energy part", "compny 12", "zzzz"].forEach((query) => search(index, query))
        done((performance.now() - started) / 4)
      })
    JS
    assert_operator ms, :<, 250, "each search took #{ms.round(1)} ms"
  end

  def eventually(wait: 10)
    page.document.synchronize(wait) { raise Capybara::ExpectationNotMet, "condition not met" unless yield }
  end

  test "a long name stays on one line in the dropdown: 13px first, the short name if there is one, an ellipsis last (one-line law)" do
    vendor = role("reactor_vendor")
    cite!(company("Massachusetts Reactor Developers of America", roles: [ vendor ], state: "MA", description: "Reactors."))
    cite!(company("Carolina Advanced Fuel Fabrication Incorporated", short_name: "Carolina Advanced Fuel", roles: [ vendor ], state: "NC", description: "Fuel."))
    cite!(company("Plain Co", roles: [ vendor ], city: "Richland", state: "WA", description: "Reactors."))
    [ 375, 320, 1440 ].each do |width|
      resize_viewport(width, 800)
      visit root_path
      field = find("input[type=search]")
      { "carolina" => "Carolina Advanced Fuel", "massachusetts" => "Massachusetts Reactor Developers of America" }.each do |query, shown|
        field.send_keys([ :control, "a" ], :backspace)
        field.send_keys(query)
        assert_selector "turbo-frame .nd-instant__row b[title]", wait: 15
        name = page.evaluate_script("(() => { const b = document.querySelector('turbo-frame .nd-instant__text > b'); return [b.textContent, b.dataset.fit || '', b.getBoundingClientRect().height, getComputedStyle(b).fontSize] })()")
        assert_equal shown, name[0], "at #{width}: the short name stands in for a very long one when there is one" if query == "carolina"
        assert_equal "small", name[1], "at #{width}: a long name drops to 13px"
        assert_equal "13px", name[3], "at #{width}: #{query}: the 13px rule wins over the utility's 15px"
        if query == "carolina"
          assert_match(/\ACarolina Advanced Fuel Fabrication Incorporated, /, find(".nd-instant__row")["aria-label"], "at #{width}: the link keeps the full name for assistive tech")
          assert_equal "Carolina Advanced Fuel Fabrication Incorporated", find(".nd-instant__text > b")[:title]
          assert find(".nd-instant__text > span")[:title].present?, "at #{width}: the meta line has its full text in title"
        end
        assert_operator name[2], :<, 30, "at #{width}: #{query}: the name is one line (24px), not two"
      end
      assert_operator page.evaluate_script("document.documentElement.scrollWidth - innerWidth"), :<=, 0, "at #{width}: no sideways scroll"
    end
  end
end
