require "test_helper"

# Enrich (#479): a requested company's own pages, read against the field
# list; only values in their quotes, quotes on the page, keys from the lists.
class DataQuality::Plugins::CompanyPagesTest < ActiveSupport::TestCase
  HOME = "https://www.acmefission.com/".freeze
  # How the page is stored, and so keyed: a bare homepage without its slash (#670).
  HOME_KEY = HOME.chomp("/").freeze
  ABOUT = "https://www.acmefission.com/about".freeze
  PAGE = <<~HTML.freeze
    <html><body><nav><a href="/about">About us</a><a href="/careers">Careers</a><a href="https://other.com/about">Elsewhere</a></nav>
    <p>Acme Fission Inc. designs small modular reactors.</p><p>Headquartered in Austin, Texas.</p><p>Founded in 2019.</p>
    <p>A world-leading innovator.</p></body></html>
  HTML

  FakeLLM = Struct.new(:data) do
    def structured(**) = DataQuality::OpenRouter::Client::Response.new(data:, model: "fake", usage: {})
  end

  setup do
    Role.create!(key: "reactor_vendor", name: "Reactor developer")
    Technology.create!(key: "smr", name: "Small modular reactor")
    @company = Organization.create!(name: "Acme Fission", website: HOME, domain: "acmefission.com", verification_status: "verified", verified_by: "human:tosin")
    stub_request(:get, "https://www.acmefission.com/robots.txt").to_return(status: 404)
    stub_request(:get, "https://www.acmefission.com/sitemap.xml").to_return(status: 404)
    stub_request(:get, HOME).to_return(body: PAGE, headers: { "Content-Type" => "text/html" })
    stub_request(:get, ABOUT).to_return(body: PAGE, headers: { "Content-Type" => "text/html" })
    # The usual addresses a click tries on a site that links to none (#758).
    stub_request(:get, %r{\Ahttps://www\.acmefission\.com/(about-us|contact|contact-us|company)\z}).to_return(status: 404)
    # A click looks a company without a headquarters up at USAspending.gov (#1030 part 3): nothing found unless a test says so.
    stub_request(:get, "https://api.usaspending.gov/robots.txt").to_return(status: 404)
    stub_request(:post, DataQuality::Plugins::CompanyPages::USASPENDING_SEARCH).to_return(body: { results: [] }.to_json)
  end

  test "crawl reads only requested companies: the home page and its own about page, then marks it read" do
    stats = DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    assert_equal({ "companies" => 0, "pages" => 0 }, stats)

    @company.update_columns(enrich_requested_at: Time.current)
    stats = DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    assert_equal({ "companies" => 1, "pages" => 2, "by_company" => { @company.id => 2 } }, stats)
    assert_equal %w[company_pages company_pages], Source.where(url: [ HOME, ABOUT ]).pluck(:source_kind)
    assert_not_requested :get, "https://other.com/about"
    assert @company.reload.enriched_at
    assert_equal({ "companies" => 0, "pages" => 0 }, DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil), "read once per request")
  end

  test "a page with NUL bytes is stored without them, and the run goes on (#981)" do
    stub_request(:get, HOME).to_return(body: PAGE.sub("<p>Founded", "<p>\0Founded").sub("<html>", "<html><title>Acme\0 Fission</title>"),
      headers: { "Content-Type" => "text/html" })
    @company.update_columns(enrich_requested_at: Time.current)
    stats = DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)

    assert_equal({ "companies" => 1, "pages" => 2, "by_company" => { @company.id => 2 } }, stats)
    home = Source.find_by!(url: HOME_KEY)
    assert_equal "ok", home.crawl_status
    assert_includes home.content_text, "<p>Founded in 2019.</p>"
    assert_not_includes home.content_text, "\0"
    assert_equal "Acme Fission", home.title
    assert @company.reload.enriched_at
  end

  test "extract keeps only values in their quotes and quotes on the page; drops marketing, people and unknown keys" do
    @company.update_columns(enrich_requested_at: Time.current)
    DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    found = {
      "description" => { "value" => "Acme Fission Inc. designs small modular reactors.", "quote" => "Acme Fission Inc. designs small modular reactors." },
      "hq_city" => { "value" => "Austin", "quote" => "Headquartered in Austin, Texas." },
      "hq_state" => { "value" => "TX", "quote" => "Headquartered in Austin, Texas." }, # not in the quote: dropped
      "founded_year" => { "value" => "2019", "quote" => "Founded in 2019." },
      "legal_name" => { "value" => "Acme Fission Inc.", "quote" => "Acme Fission Inc. is a reactor company." }, # quote not on the page
      "roles" => [ { "key" => "reactor_vendor", "quote" => "designs small modular reactors" }, { "key" => "ceo", "quote" => "Founded in 2019." } ],
      "technologies" => [ { "key" => "smr", "quote" => "small modular reactors" } ]
    }
    plugin = DataQuality::Plugins::CompanyPages.new(llm: FakeLLM.new(found))
    claims = plugin.extract(Source.find_by!(url: ABOUT), nil) # the About page carries the description

    assert_equal [ [ "organization", "description" ], [ "organization", "hq_city" ], [ "organization", "founded_year" ],
      [ "organization_technology", "smr" ] ], # no categories: Data Quality's, by hand (28 Oct)
      claims.map { |c| [ c[:kind], c[:payload].except("name", "organization").first&.then { |k, v| c[:kind] == "organization" ? k : v } ] }
    assert(claims.all? { |c| c[:quote].present? })
  end

  test "a description must be inside its own quote, not just somewhere on the page" do
    @company.update_columns(enrich_requested_at: Time.current)
    DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    found = { "description" => { "value" => "Acme Fission Inc. designs small modular reactors.", "quote" => "Founded in 2019." },
      "hq_city" => nil, "hq_state" => nil, "founded_year" => nil, "legal_name" => nil, "roles" => [], "technologies" => [] }
    assert_empty DataQuality::Plugins::CompanyPages.new(llm: FakeLLM.new(found)).extract(Source.find_by!(url: HOME), nil)
  end

  test "the instructions carry Data Quality's rules" do
    rules = DataQuality::Plugins::CompanyPages::INSTRUCTIONS
    assert_includes rules, "a menu heading, a navigation label or a list\nof links is not enough"
    assert_includes rules, "If the page is about another company"
    assert_includes rules, "Never when the page lists several offices, plants or sites without marking one as the main one"
  end

  test "part 2: a listing with its ticker in the quote, and links naming the other party, in the directory's verbs" do
    page = <<~HTML
      <html><body><p>Acme Fission Inc. designs small modular reactors.</p><p>Acme Fission trades on NASDAQ under the symbol ACME.</p>
      <p>Acme Fission supplies fuel to Bright Power.</p><p>Acme Fission operates Latest Point.</p><p>Big Fund invested in Acme Fission.</p></body></html>
    HTML
    stub_request(:get, HOME).to_return(body: page, headers: { "Content-Type" => "text/html" })
    @company.update_columns(enrich_requested_at: Time.current)
    DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    found = { "description" => nil, "hq_city" => nil, "hq_state" => nil, "founded_year" => nil, "legal_name" => nil, "roles" => [], "technologies" => [],
      "listing" => { "exchange" => "NASDAQ", "ticker" => "ACME", "quote" => "Acme Fission trades on NASDAQ under the symbol ACME." },
      "links" => [
        { "other" => "Bright Power", "other_is" => "company", "verb" => "supplies", "company_first" => true, "quote" => "Acme Fission supplies fuel to Bright Power." },
        { "other" => "Big Fund", "other_is" => "company", "verb" => "invests_in", "company_first" => false, "quote" => "Big Fund invested in Acme Fission." },
        { "other" => "Latest Point", "other_is" => "plant", "verb" => "operates", "company_first" => true, "quote" => "Acme Fission operates Latest Point." },
        { "other" => "Ghost Co", "other_is" => "company", "verb" => "funds", "company_first" => true, "quote" => "Acme Fission operates Latest Point." } # other not in quote
      ] }
    claims = DataQuality::Plugins::CompanyPages.new(llm: FakeLLM.new(found)).extract(Source.find_by!(url: HOME), nil)

    assert_includes claims, { kind: "organization", payload: { "name" => "Acme Fission", "exchange" => "NASDAQ", "ticker" => "ACME" },
      quote: "Acme Fission trades on NASDAQ under the symbol ACME." }
    assert_includes claims.map { |c| c[:payload] }, { "from_organization" => { "name" => "Acme Fission" }, "to_organization" => { "name" => "Bright Power" }, "relationship_type" => "supplies" }
    assert_includes claims.map { |c| c[:payload] }, { "from_organization" => { "name" => "Big Fund" }, "to_organization" => { "name" => "Acme Fission" }, "relationship_type" => "invests_in" }
    assert_includes claims.map { |c| c[:payload] }, { "organization" => { "name" => "Acme Fission" }, "facility" => { "name" => "Latest Point" }, "relationship_type" => "operates" }
    assert(claims.none? { |c| c[:payload].to_s.include?("Ghost Co") })
  end

  test "part 3: a company's EDGAR record gives its listing and business address (never its upper-case name as a legal name), each quoting the record" do
    edgar = "https://data.sec.gov/submissions/CIK0001849056.json?enrich=1"
    record = '{"cik":"0001849056","name":"OKLO INC.","tickers":["OKLO"],"exchanges":["NYSE"],"addresses":{"mailing":{"city":"X"},' \
      '"business":{"street1":"3190 Coronado Dr.","city":"SANTA CLARA","stateOrCountry":"CA","zipCode":"95054"}}}'
    stub_request(:get, "https://data.sec.gov/robots.txt").to_return(status: 404)
    stub_request(:get, edgar).to_return(body: record, headers: { "Content-Type" => "application/json" })
    @company.update_columns(enrich_requested_at: Time.current, sec_cik: "0001849056")

    DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    claims = DataQuality::Plugins::CompanyPages.new.extract(Source.find_by!(url: edgar), nil)
    assert_equal [ { "name" => "Acme Fission", "exchange" => "NYSE", "ticker" => "OKLO" },
      { "name" => "Acme Fission", "hq_city" => "Santa Clara", "hq_state" => "CA" } ], claims.map { |c| c[:payload] }
    assert(claims.all? { |c| record.include?(c[:quote]) }, "every quote is a fragment of the record")
    assert_requested :get, edgar

    source = Source.find_by!(url: edgar)
    [ '"tickers":["BRK-A","BRK-B"],"exchanges":["NYSE","NYSE"],"addresses":{"business":{"street1":"PO Box 12","city":"OMAHA","stateOrCountry":"NE"}}}',
      '"tickers":["OKLO"],"exchanges":["NYSE","Nasdaq"],"addresses":{"business":{"street1":"1 Bay St","city":"TORONTO","stateOrCountry":"A6"}}}',
      '"tickers":["A","B"],"exchanges":["NYSE","NYSE"],"addresses":{"business":{"street1":"Post Office Box 12","city":"OMAHA","stateOrCountry":"NE"}}}' ].each do |rest|
      source.update_columns(content_text: '{"cik":"0001849056","name":"OKLO INC.",' + rest)
      assert_empty DataQuality::Plugins::CompanyPages.new.extract(source, nil), "several tickers, a PO box or a non-US code give nothing"
    end
  end

  test "a state by name is kept as its code; www and bare host are one site; a newer request made during a read stays waiting" do
    @company.update_columns(enrich_requested_at: 1.minute.ago)
    stub_request(:get, HOME).to_return(body: '<a href="https://acmefission.com/about">About</a><p>Headquartered in Austin, Texas.</p>', headers: { "Content-Type" => "text/html" })
    stub_request(:get, "https://acmefission.com/robots.txt").to_return(status: 404)
    stub_request(:get, "https://acmefission.com/about").to_return(body: PAGE, headers: { "Content-Type" => "text/html" })
    directory = DataQuality::DirectoryClient.new
    queued = directory.enrich_queue
    @company.update_columns(enrich_requested_at: Time.current) # a newer request, mid-read
    DataQuality::Plugins::CompanyPages.new(directory: Struct.new(:queue, :real) do
      def enrich_queue(**) = queue
      def method_missing(name, ...) = real.public_send(name, ...)
      def respond_to_missing?(*) = true
    end.new(queued, directory)).crawl(nil)
    assert_requested :get, "https://acmefission.com/about"
    assert_equal [ @company.id ], directory.enrich_queue.map(&:first), "the newer request still waits"

    found = { "description" => nil, "hq_city" => nil, "founded_year" => nil, "legal_name" => nil, "roles" => [], "technologies" => [],
      "hq_state" => { "value" => "Texas", "quote" => "Headquartered in Austin, Texas." } }
    claims = DataQuality::Plugins::CompanyPages.new(llm: FakeLLM.new(found)).extract(Source.find_by!(url: HOME), nil)
    assert_equal [ { "name" => "Acme Fission", "hq_state" => "TX" } ], claims.map { |c| c[:payload] }
  end

  test "a link needs a quote naming both parties, stating what is so now; an owner's quote says it owns" do
    page = <<~HTML
      <html><body><p>Bright Power supplies Dim Power.</p><p>Acme Fission plans to supply Bright Power.</p>
      <p>Acme Fission hosts the Latest Point site.</p><p>Acme Fission owns 40% of Latest Point.</p><p>We supply fuel to Bright Power.</p></body></html>
    HTML
    stub_request(:get, HOME).to_return(body: page, headers: { "Content-Type" => "text/html" })
    @company.update_columns(enrich_requested_at: Time.current)
    DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    link = ->(other, other_is, verb, quote) { { "other" => other, "other_is" => other_is, "verb" => verb, "company_first" => true, "quote" => quote } }
    found = { "description" => nil, "hq_city" => nil, "hq_state" => nil, "founded_year" => nil, "legal_name" => nil, "roles" => [], "technologies" => [],
      "listing" => nil, "links" => [
        link.("Bright Power", "company", "supplies", "Bright Power supplies Dim Power."),               # neither party is this company
        link.("Bright Power", "company", "supplies", "Acme Fission plans to supply Bright Power."),     # a plan
        link.("Latest Point", "plant", "owns", "Acme Fission hosts the Latest Point site."),          # hosting isn't owning
        link.("Latest Point", "plant", "owns", "Acme Fission owns 40% of Latest Point."),
        link.("Bright Power", "company", "supplies", "We supply fuel to Bright Power.") ] }
    claims = DataQuality::Plugins::CompanyPages.new(llm: FakeLLM.new(found)).extract(Source.find_by!(url: HOME), nil)
    assert_equal [ "Acme Fission owns 40% of Latest Point.", "We supply fuel to Bright Power." ], claims.map { |c| c[:quote] }
  end

  test "a round the company says it raised is an announced deal term on the company, every value in its quote; a re-read lands on the same row" do
    page = <<~HTML
      <html><body><p>On December 6, 2024, Acme Fission closed a $37 million Series B.</p><p>We plan to raise a $500 million Series C.</p>
      <p>Bright Power raised $9 million.</p><p>We raised $12.5M in seed funding.</p>
      <p>We secured a $28M DOE award.</p><p>We closed a $5M financing contract.</p><p>We raised more than $90 million in our Series C.</p>
      <p>We announced on March 1, 2024 that we raised a $3 million seed round.</p></body></html>
    HTML
    stub_request(:get, HOME).to_return(body: page, headers: { "Content-Type" => "text/html" })
    @company.update_columns(enrich_requested_at: Time.current)
    DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    round = ->(amount, name, date, quote) { { "amount" => amount, "round" => name, "date" => date, "quote" => quote } }
    found = { "description" => nil, "hq_city" => nil, "hq_state" => nil, "founded_year" => nil, "legal_name" => nil, "roles" => [], "technologies" => [],
      "listing" => nil, "links" => [], "rounds" => [
        round.("$37 million", "Series B", "December 6, 2024", "On December 6, 2024, Acme Fission closed a $37 million Series B."),
        round.("$500 million", "Series C", nil, "We plan to raise a $500 million Series C."),  # a plan
        round.("$9 million", nil, nil, "Bright Power raised $9 million."),                     # another company's
        round.("$40 million", "Series B", nil, "On December 6, 2024, Acme Fission closed a $37 million Series B."), # not the quote's amount
        round.("$12.5M", "seed", nil, "We raised $12.5M in seed funding."),
        round.("$28M", nil, nil, "We secured a $28M DOE award."),                                    # an award
        round.("$5M", nil, nil, "We closed a $5M financing contract."),                               # a contract
        round.("$90 million", "Series C", nil, "We raised more than $90 million in our Series C."),   # inexact
        round.("$3 million", "seed", "March 1, 2024", "We announced on March 1, 2024 that we raised a $3 million seed round.") ] }
    claims = DataQuality::Plugins::CompanyPages.new(llm: FakeLLM.new(found)).extract(Source.find_by!(url: HOME), nil)
    assert_equal [
      { "organization" => { "name" => "Acme Fission" }, "link_type" => "Organization", "term_type" => "funding_round", "status" => "announced",
        "external_id" => "page:#{HOME_KEY}#series b 37000000.0 2024-12-06", "amount_usd" => "37000000.0", "round" => "Series B", "starts_on" => "2024-12-06" },
      { "organization" => { "name" => "Acme Fission" }, "link_type" => "Organization", "term_type" => "funding_round", "status" => "announced",
        "external_id" => "page:#{HOME_KEY}#seed 12500000.0", "amount_usd" => "12500000.0", "round" => "seed" },
      { "organization" => { "name" => "Acme Fission" }, "link_type" => "Organization", "term_type" => "funding_round", "status" => "announced",
        "external_id" => "page:#{HOME_KEY}#seed 3000000.0", "amount_usd" => "3000000.0", "round" => "seed" } ], claims.map { |c| c[:payload] }
    assert(claims.all? { |c| c[:kind] == "deal_term" })
  end

  test "a listing needs its exchange in the quote; a provisional link is left to deal terms; an announcement's date isn't a closing date" do
    page = <<~HTML
      <html><body><p>Acme Fission trades under the symbol ACME.</p><p>Acme Fission signed an MOU with Bright Power to supply fuel.</p>
      <p>On March 1, 2024, we announced that we had closed a $3 million seed round.</p></body></html>
    HTML
    stub_request(:get, HOME).to_return(body: page, headers: { "Content-Type" => "text/html" })
    @company.update_columns(enrich_requested_at: Time.current)
    DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    found = { "description" => nil, "hq_city" => nil, "hq_state" => nil, "founded_year" => nil, "legal_name" => nil, "roles" => [], "technologies" => [],
      "listing" => { "exchange" => "NASDAQ", "ticker" => "ACME", "quote" => "Acme Fission trades under the symbol ACME." },
      "links" => [ { "other" => "Bright Power", "other_is" => "company", "verb" => "supplies", "company_first" => true,
        "quote" => "Acme Fission signed an MOU with Bright Power to supply fuel." } ],
      "rounds" => [ { "amount" => "$3 million", "round" => "seed", "date" => "March 1, 2024",
        "quote" => "On March 1, 2024, we announced that we had closed a $3 million seed round." } ] }
    claims = DataQuality::Plugins::CompanyPages.new(llm: FakeLLM.new(found)).extract(Source.find_by!(url: HOME), nil)
    assert_equal [ "deal_term" ], claims.map { |c| c[:kind] }, "no listing without NASDAQ in the quote, no plain link from an MOU"
    assert_nil claims.sole[:payload]["starts_on"], "March 1 is when it was announced"
  end

  test "an amount stands whole and in US dollars; a closing date after the verb counts; a reread with $37M is the same round" do
    page = <<~HTML
      <html><body><p>Acme Fission closed a $37 million Series B on December 6, 2024.</p><p>We raised $12 million CAD in a seed round.</p>
      <p>Acme Fission closed a $37M Series B on December 6, 2024.</p></body></html>
    HTML
    stub_request(:get, HOME).to_return(body: page, headers: { "Content-Type" => "text/html" })
    @company.update_columns(enrich_requested_at: Time.current)
    DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    round = ->(amount, name, date, quote) { { "amount" => amount, "round" => name, "date" => date, "quote" => quote } }
    found = { "description" => nil, "hq_city" => nil, "hq_state" => nil, "founded_year" => nil, "legal_name" => nil, "roles" => [], "technologies" => [],
      "listing" => nil, "links" => [], "deals" => [], "rounds" => [
        round.("$37", "Series B", nil, "Acme Fission closed a $37 million Series B on December 6, 2024."),                     # a prefix
        round.("$37 million", "Series B", "December 6, 2024", "Acme Fission closed a $37 million Series B on December 6, 2024."),
        round.("$12 million", "seed", nil, "We raised $12 million CAD in a seed round."),                                    # not US dollars
        round.("$37M", "Series B", "December 6, 2024", "Acme Fission closed a $37M Series B on December 6, 2024.") ] }
    claims = DataQuality::Plugins::CompanyPages.new(llm: FakeLLM.new(found)).extract(Source.find_by!(url: HOME), nil)
    payloads = claims.map { |c| c[:payload] }
    assert_equal [ "37000000.0", "37000000.0" ], payloads.map { |p| p["amount_usd"] }
    assert_equal "2024-12-06", payloads.first["starts_on"]
    assert_equal 1, payloads.map { |p| p["external_id"] }.uniq.size, "$37 million and $37M are one round"
  end

  test "an amount ending a sentence counts; tickers with digits or a hyphen are kept" do
    page = "<html><body><p>We closed a Series B funding round of $37 million.</p><p>Acme Fission is listed on NYSE as BRK-B.</p></body></html>"
    stub_request(:get, HOME).to_return(body: page, headers: { "Content-Type" => "text/html" })
    @company.update_columns(enrich_requested_at: Time.current)
    DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    found = { "description" => nil, "hq_city" => nil, "hq_state" => nil, "founded_year" => nil, "legal_name" => nil, "roles" => [], "technologies" => [],
      "listing" => { "exchange" => "NYSE", "ticker" => "BRK-B", "quote" => "Acme Fission is listed on NYSE as BRK-B." }, "links" => [],
      "rounds" => [ { "amount" => "$37 million", "round" => "Series B", "date" => nil, "quote" => "We closed a Series B funding round of $37 million." } ] }
    claims = DataQuality::Plugins::CompanyPages.new(llm: FakeLLM.new(found)).extract(Source.find_by!(url: HOME), nil)
    assert_equal [ "BRK-B", "37000000.0" ], [ claims.find { |c| c[:payload]["ticker"] }&.dig(:payload, "ticker"), claims.find { |c| c[:kind] == "deal_term" }&.dig(:payload, "amount_usd") ]
  end

  test "two unnamed rounds of one amount on a page are two rounds" do
    page = <<~HTML
      <html><body><p>On December 6, 2024, Acme Fission closed a $5 million round of funding.</p>
      <p>On March 1, 2026, Acme Fission closed a $5 million round of funding.</p></body></html>
    HTML
    stub_request(:get, HOME).to_return(body: page, headers: { "Content-Type" => "text/html" })
    @company.update_columns(enrich_requested_at: Time.current)
    DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    rounds = [ [ "December 6, 2024", "On December 6, 2024, Acme Fission closed a $5 million round of funding." ],
      [ "March 1, 2026", "On March 1, 2026, Acme Fission closed a $5 million round of funding." ] ]
    found = { "description" => nil, "hq_city" => nil, "hq_state" => nil, "founded_year" => nil, "legal_name" => nil, "roles" => [], "technologies" => [],
      "listing" => nil, "links" => [], "rounds" => rounds.map { |date, quote| { "amount" => "$5 million", "round" => nil, "date" => date, "quote" => quote } } }
    claims = DataQuality::Plugins::CompanyPages.new(llm: FakeLLM.new(found)).extract(Source.find_by!(url: HOME), nil)
    assert_equal 2, claims.map { |c| c[:payload]["external_id"] }.uniq.size
  end

  test "an approximate amount isn't a round's amount; Enrich's SEC record has its own address, apart from Form D's" do
    page = "<html><body><p>We raised around $37 million in a Series B round.</p><p>We raised roughly $9 million in a seed round.</p></body></html>"
    stub_request(:get, HOME).to_return(body: page, headers: { "Content-Type" => "text/html" })
    @company.update_columns(enrich_requested_at: Time.current)
    DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    found = { "description" => nil, "hq_city" => nil, "hq_state" => nil, "founded_year" => nil, "legal_name" => nil, "roles" => [], "technologies" => [],
      "listing" => nil, "links" => [], "rounds" => [
        { "amount" => "$37 million", "round" => "Series B", "date" => nil, "quote" => "We raised around $37 million in a Series B round." },
        { "amount" => "$9 million", "round" => "seed", "date" => nil, "quote" => "We raised roughly $9 million in a seed round." } ] }
    assert_empty DataQuality::Plugins::CompanyPages.new(llm: FakeLLM.new(found)).extract(Source.find_by!(url: HOME), nil)
    assert_not_equal format(DataQuality::Plugins::SecFormD::SUBMISSIONS_URL, "0001849056"), format(DataQuality::Plugins::CompanyPages::EDGAR, 1_849_056)
  end

  test "an unnamed, undated round read again with its amount reworded is the same round" do
    plugin = DataQuality::Plugins::CompanyPages.new
    ids = [ [ "$5 million", "We closed a funding round of $5 million." ], [ "$5M", "We closed a funding round of $5M." ] ].map do |amount, quote|
      plugin.send(:funding_round, "Acme Fission", { "amount" => amount, "round" => nil, "date" => nil, "quote" => quote }, ->(_v, _q) { true }, HOME)[:payload]["external_id"]
    end
    assert_equal 1, ids.uniq.size, ids.inspect
  end

  test "a deal runs buyer to seller for power and supplier to buyer for supply; loose agreement words aren't deals" do
    page = <<~HTML
      <html><body><p>Acme Fission signed a power purchase agreement with Big Data Co for 500 MW on March 3, 2026.</p>
      <p>We signed a memorandum of understanding with Grid Co to buy its power.</p>
      <p>We signed a memorandum of understanding with Fuel Co for fuel supply.</p>
      <p>We signed a PPA with Later Co for 300 MW, and plan to sign another.</p>
      <p>Bright Power signed a PPA with Dim Power for 100 MW.</p><p>We work within the regulatory framework with Rule Co.</p>
      <p>We signed a supply agreement with Steel Co for up to $80 million.</p></body></html>
    HTML
    stub_request(:get, HOME).to_return(body: page, headers: { "Content-Type" => "text/html" })
    @company.update_columns(enrich_requested_at: Time.current)
    DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    deal = ->(other, role, goods, capacity, date, quote) { { "other" => other, "role" => role, "goods" => goods, "amount" => nil, "capacity" => capacity, "date" => date, "quote" => quote } }
    found = { "description" => nil, "hq_city" => nil, "hq_state" => nil, "founded_year" => nil, "legal_name" => nil, "roles" => [], "technologies" => [],
      "listing" => nil, "links" => [], "rounds" => [], "deals" => [
        deal.("Big Data Co", "seller", "power", "500 MW", "March 3, 2026", "Acme Fission signed a power purchase agreement with Big Data Co for 500 MW on March 3, 2026."),
        deal.("Grid Co", "buyer", "power", nil, nil, "We signed a memorandum of understanding with Grid Co to buy its power."),
        deal.("Fuel Co", "buyer", "supply", nil, nil, "We signed a memorandum of understanding with Fuel Co for fuel supply."),
        deal.("Later Co", "seller", "power", "300 MW", nil, "We signed a PPA with Later Co for 300 MW, and plan to sign another."), # a plan in the quote
        deal.("Dim Power", "seller", "power", "100 MW", nil, "Bright Power signed a PPA with Dim Power for 100 MW."),               # two other companies
        deal.("Rule Co", "seller", "power", nil, nil, "We work within the regulatory framework with Rule Co."),                     # not an agreement
        deal.("Steel Co", "seller", "supply", nil, nil, "We signed a supply agreement with Steel Co for up to $80 million.") ] }    # inexact
    claims = DataQuality::Plugins::CompanyPages.new(llm: FakeLLM.new(found)).extract(Source.find_by!(url: HOME), nil)
    ends = ->(claim) { [ claim[:payload].dig("from_organization", "name"), claim[:payload]["relationship_type"], claim[:payload].dig("to_organization", "name"), claim[:payload]["agreement"] ] }
    assert_equal [
      [ "Big Data Co", "offtake_with", "Acme Fission", "ppa" ],   # Big Data Co buys Acme's power
      [ "Acme Fission", "offtake_with", "Grid Co", "mou" ],       # Acme buys Grid Co's power
      [ "Fuel Co", "supplies", "Acme Fission", "mou" ] ], claims.map(&ends)
    first = claims.first[:payload]
    assert_equal [ "announced", "500.0", "2026-03-03", "page:#{HOME_KEY}#big data co ppa 500.0 mw 2026-03-03" ], first.values_at("status", "capacity_mw", "signed_on", "external_id")
  end

  test "a capacity stands whole; an announcement's date isn't a signing date; two same-size deals with one company stay two" do
    page = <<~HTML
      <html><body><p>We signed a PPA with Big Data Co for 1,500 MW.</p>
      <p>On March 1, 2026, we announced that we had signed a PPA with Grid Co for 500 MW.</p>
      <p>We signed a PPA with Grid Co for 500 MW in 2024.</p></body></html>
    HTML
    stub_request(:get, HOME).to_return(body: page, headers: { "Content-Type" => "text/html" })
    @company.update_columns(enrich_requested_at: Time.current)
    DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    deal = ->(other, capacity, date, quote) { { "other" => other, "role" => "seller", "goods" => "power", "amount" => nil, "capacity" => capacity, "date" => date, "quote" => quote } }
    found = { "description" => nil, "hq_city" => nil, "hq_state" => nil, "founded_year" => nil, "legal_name" => nil, "roles" => [], "technologies" => [],
      "listing" => nil, "links" => [], "rounds" => [], "deals" => [
        deal.("Big Data Co", "500 MW", nil, "We signed a PPA with Big Data Co for 1,500 MW."),
        deal.("Grid Co", "500 MW", "March 1, 2026", "On March 1, 2026, we announced that we had signed a PPA with Grid Co for 500 MW."),
        deal.("Grid Co", "500 MW", nil, "We signed a PPA with Grid Co for 500 MW in 2024.") ] }
    payloads = DataQuality::Plugins::CompanyPages.new(llm: FakeLLM.new(found)).extract(Source.find_by!(url: HOME), nil).map { |c| c[:payload] }
    assert_equal [ "Grid Co", "Grid Co" ], payloads.map { |p| p.dig("from_organization", "name") }, "500 MW from '1,500 MW' is dropped"
    assert_nil payloads.first["signed_on"]
    assert_equal 2, payloads.map { |p| p["external_id"] }.uniq.size
  end

  test "gap fill: a published company with empty basics is read without being asked; one without a website is listed" do
    role = Role.create!(key: "gap_fill_test", name: "Gap fill test")
    OrganizationRole.create!(organization: @company, role:).verify!(by: "human:tosin")
    siteless = Organization.create!(name: "Siteless Fission", verification_status: "verified", verified_by: "human:tosin")
    OrganizationRole.create!(organization: siteless, role:).verify!(by: "human:tosin")
    stats = DataQuality::Stages::Crawl.call(plugin: DataQuality::Plugins::CompanyPages.new).stats

    assert_equal [ 1, 1 ], stats.values_at("gap_fill", "companies")
    assert_includes stats["gaps_without_website"], "Siteless Fission"
    assert @company.reload.enriched_at

    @company.update_columns(enrich_requested_at: nil, enriched_at: nil)
    assert_nil DataQuality::Stages::Crawl.call(plugin: DataQuality::Plugins::CompanyPages.new).stats["gap_fill"], "once a day, however the run starts"
  end

  test "companies that share one website each get their own findings; the domain's owner doesn't (#534)" do
    @company.update_columns(domain: nil)
    sister = Organization.create!(name: "Acme Sister Fission", website: HOME, verification_status: "verified", verified_by: "human:tosin")
    owner = Organization.create!(name: "Acme Holdings", website: "https://www.acmefission.com/", domain: "acmefission.com", verification_status: "verified", verified_by: "human:tosin")
    found = { "description" => { "value" => "Founded in 2019.", "quote" => "Founded in 2019." },
      "hq_city" => nil, "hq_state" => nil, "founded_year" => nil, "legal_name" => nil, "roles" => [], "technologies" => [] }

    sister.update_columns(enrich_requested_at: Time.current)
    DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    home = Source.find_by!(url: HOME)
    assert_equal sister.id, home.enrich_organization_id
    about = Source.find_by!(url: ABOUT)
    assert_equal [ "Acme Sister Fission" ], DataQuality::Plugins::CompanyPages.new(llm: FakeLLM.new(found)).extract(about, nil).map { |c| c[:payload]["name"] }.uniq
    refute_equal owner.id, home.enrich_organization_id
  end

  test "two queued companies on one website: the second waits a night, then its page is extracted again in its name (#534)" do
    @company.update_columns(domain: nil)
    sister = Organization.create!(name: "Acme Sister Fission", website: HOME, verification_status: "verified", verified_by: "human:tosin")
    @company.update_columns(enrich_requested_at: 2.minutes.ago)
    sister.update_columns(enrich_requested_at: 1.minute.ago)

    stats = DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    assert_equal 1, stats["deferred_shared_website"]
    home = Source.find_by!(url: HOME)
    assert_equal @company.id, home.enrich_organization_id
    assert_nil sister.reload.enriched_at, "still waiting"
    home.update_columns(extracted_sha256: "x", extracted_rows_sha256: "y")

    travel 1.day do
      DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
      home.reload
      assert_equal sister.id, home.enrich_organization_id
      assert_nil home.extracted_sha256, "extracted again, for the sister"
      assert sister.reload.enriched_at
    end
  end

  test "a home page that redirects: its relative links are read from where it ended (#525)" do
    stub_request(:get, HOME).to_return(status: 301, headers: { "Location" => "#{HOME}en/" })
    stub_request(:get, "#{HOME}en/").to_return(body: '<a href="about">About us</a>', headers: { "Content-Type" => "text/html" })
    en_about = stub_request(:get, "#{HOME}en/about").to_return(body: PAGE, headers: { "Content-Type" => "text/html" })
    @company.update_columns(enrich_requested_at: Time.current)

    DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    assert_equal "#{HOME}en/", Source.find_by!(url: HOME).final_url
    assert_requested en_about
  end

  test "one description per company per read: only its About page's (DQ, 31 Oct)" do
    found = { "description" => { "value" => "Acme Fission Inc. designs small modular reactors.", "quote" => "Acme Fission Inc. designs small modular reactors." },
      "hq_city" => nil, "hq_state" => nil, "founded_year" => nil, "legal_name" => nil, "roles" => [], "technologies" => [] }
    @company.update_columns(enrich_requested_at: Time.current)
    DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    plugin = DataQuality::Plugins::CompanyPages.new(llm: FakeLLM.new(found))
    descriptions = ->(url) { plugin.extract(Source.find_by!(url:), nil).count { |c| c[:payload].key?("description") } }

    assert_equal 0, descriptions.(HOME), "the home page yields to the About page"
    assert_equal 1, descriptions.(ABOUT)
  end

  test "a CIK company with a malformed website: EDGAR is read, the website skipped, the request finished" do
    @company.update_columns(website: "https://bad host", sec_cik: "0001018724", enrich_requested_at: Time.current)
    stub_request(:get, "https://data.sec.gov/robots.txt").to_return(status: 404)
    stub_request(:get, %r{data\.sec\.gov/submissions/CIK0001018724\.json}).to_return(body: { name: "ACME", addresses: { business: {} } }.to_json)
    stats = DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    assert_equal 1, stats["companies"]
    assert @company.reload.enriched_at
  end

  test "the description page: who-we-are and about.html count as About; a blocked About page yields to the home page" do
    plugin = DataQuality::Plugins::CompanyPages.new
    home = Source.create!(url: HOME, source_kind: "company_pages", crawl_status: "ok", content_text: "x", enrich_organization_id: @company.id)
    who = Source.create!(url: "https://www.acmefission.com/who-we-are", source_kind: "company_pages", crawl_status: "ok", content_text: "x", enrich_organization_id: @company.id)
    company = DataQuality::DirectoryClient.new.organization(id: @company.id)
    assert plugin.send(:description_page?, who, company)
    refute plugin.send(:description_page?, home, company)

    who.update_columns(crawl_status: "blocked")
    assert plugin.send(:description_page?, home, company), "an unreadable About page doesn't win"
    assert_match DataQuality::Plugins::CompanyPages::ABOUT_PAGE, "/about.html"
  end

  test "EDGAR's website for a company with none on file (2 Nov)" do
    @company.update_columns(website: nil, sec_cik: "0001018724", enrich_requested_at: Time.current)
    stub_request(:get, "https://data.sec.gov/robots.txt").to_return(status: 404)
    stub_request(:get, %r{data\.sec\.gov/submissions/CIK0001018724\.json}).to_return(body: { name: "ACME", website: "www.acmefission.com", addresses: { business: {} } }.to_json)
    DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    source = Source.find_by!(url: format(DataQuality::Plugins::CompanyPages::EDGAR, 1018724))
    claim = DataQuality::Plugins::CompanyPages.new.extract(source, nil).find { |c| c[:payload].key?("website") }
    assert_equal "https://www.acmefission.com", claim[:payload]["website"]
    assert_includes claim[:quote], "www.acmefission.com"
  end

  test "an SEC record extracted before the website claim is extracted again on its next read" do
    @company.update_columns(sec_cik: "0001018724", enrich_requested_at: Time.current)
    stub_request(:get, "https://data.sec.gov/robots.txt").to_return(status: 404)
    stub_request(:get, %r{data\.sec\.gov/submissions/CIK0001018724\.json}).to_return(body: { name: "ACME", website: "acme.example", addresses: { business: {} } }.to_json)
    DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    edgar = Source.find_by!(url: format(DataQuality::Plugins::CompanyPages::EDGAR, 1018724))
    edgar.update_columns(extracted_sha256: edgar.content_sha256, extracted_rows_sha256: edgar.content_sha256, fetched_at: 2.days.ago)
    @company.update_columns(enrich_requested_at: Time.current)
    DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    assert_nil edgar.reload.extracted_sha256
  end

  test "a new pending company gets its category proposed from its own page; a published one doesn't (PM, 10 Nov)" do
    @company.update_columns(enrich_requested_at: Time.current)
    DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    found = { "roles" => [ { "key" => "reactor_vendor", "quote" => "designs small modular reactors" } ] }
    roles = -> { DataQuality::Plugins::CompanyPages.new(llm: FakeLLM.new(found)).extract(Source.find_by!(url: ABOUT), nil).select { |c| c[:kind] == "organization_role" } }
    assert_empty roles.call, "a published company: no new role"
    OrganizationRole.create!(organization: @company, role: Role.find_by!(key: "reactor_vendor")).verify!(by: "human:tosin")
    assert_equal 1, roles.call.size, "its own published role is still sighted, so a re-read never drops it"
    OrganizationRole.where(organization: @company).delete_all
    @company.update_columns(verification_status: "pending", verified_by: nil)
    assert_equal [ { "organization" => { "name" => "Acme Fission" }, "role" => "reactor_vendor" } ], roles.call.map { |c| c[:payload] }
  end

  test "both nightly budgets are read in the first run: 15 new and 15 backlog companies (Copilot)" do
    Organization.update_all(enrich_requested_at: Time.current, enriched_at: Time.current)
    role = Role.find_by!(key: "reactor_vendor")
    ids = (1..30).map do |n|
      site = "https://co#{n}.example"
      stub_request(:get, "#{site}/robots.txt").to_return(status: 404)
      stub_request(:get, "#{site}/sitemap.xml").to_return(status: 404)
      stub_request(:get, site).to_return(body: "<html><body><p>Company #{n}.</p></body></html>", headers: { "Content-Type" => "text/html" })
      if n <= 15
        Organization.create!(name: "New Co #{n}", website: site)
      else
        Organization.create!(name: "Old Co #{n}", website: site, verification_status: "verified", verified_by: "human:tosin").tap do |org|
          OrganizationRole.create!(organization: org, role:).verify!(by: "human:tosin")
        end
      end.id
    end
    plugin = DataQuality::Plugins::CompanyPages.new(fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { }))
    stats = plugin.crawl(nil)
    assert_equal 30, stats["gap_fill"]
    assert_equal 30, Organization.where(id: ids).where.not(enriched_at: nil).count, "every requested company is read the same night"
  end

  test "an HQ from a contact page only when labelled main or the page's one address (DQ, 10 Nov)" do
    plugin = DataQuality::Plugins::CompanyPages.new
    allowed = ->(quote, page) { plugin.send(:hq_quote_allowed?, quote, page) }
    assert allowed.("Corporate Office: Acme Fission, 1 Main St, Austin, TX 78701", "Corporate Office: Acme Fission, 1 Main St, Austin, TX 78701. Plant: Ely, NV 89301")
    assert allowed.("Acme Fission, 1 Main St, Austin, TX 78701", "Contact us. Acme Fission, 1 Main St, Austin, TX 78701")
    refute allowed.("Acme Fission, 1 Main St, Austin, TX 78701", "Offices: 1 Main St, Austin, TX 78701. 2 Elm St, Ely, NV 89301"), "one of several unmarked"
    refute allowed.("Our team works in Austin", "Our team works in Austin"), "no address, no label"
    refute allowed.("Acme Fission, 1 Main St, Austin, TX 78701", "Offices: 1 Main St, Austin, TX 78701. 2 Elm St, Austin, TX 78701"), "two streets, one ZIP"
    assert allowed.("Acme Fission, 1 Main St, Austin, TX 78701", "Acme Fission, 1 Main St, Austin, TX 78701. Footer: 1 Main St, Austin, TX 78701"), "one address, repeated"
  end

  # A click on Enrich, as Backend's flag will say it (#758).
  DeepDirectory = Class.new(DataQuality::DirectoryClient) do
    def enrich_queue(**) = super.map { |row| row[0, 5] + [ true ] }
  end

  test "a click on a one-page site with no links tries its usual About and Contact addresses; a nightly read doesn't (#758)" do
    stub_request(:get, HOME).to_return(body: "<html><body><p>Acme Fission Inc. designs reactors.</p></body></html>", headers: { "Content-Type" => "text/html" })
    stub_request(:get, %r{\Ahttps://www\.acmefission\.com/(about-us|contact|contact-us|company)\z}).to_return(status: 404)
    @company.update_columns(enrich_requested_at: Time.current)
    DataQuality::Plugins::CompanyPages.new(gap_fill: 0).crawl(nil)
    assert_not_requested :get, "https://www.acmefission.com/contact"

    @company.update_columns(enrich_requested_at: Time.current, enrich_deep: true)
    stats = DataQuality::Plugins::CompanyPages.new(gap_fill: 0, fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { })).crawl(nil)
    %w[about about-us contact contact-us company].each { |path| assert_requested :get, "https://www.acmefission.com/#{path}" }
    assert_equal 6, stats["pages"]
  end

  test "a rejected proposal isn't proposed again by a re-read; a different one is (#758, Copilot)" do
    plugin = DataQuality::Plugins::CompanyPages.new(gap_fill: 0, llm: FakeLLM.new({}))
    source = Source.create!(url: HOME_KEY, source_kind: "company_pages", crawl_status: "ok", content_text: "<p>x</p>", content_sha256: "a")
    payload = { "name" => "Acme Fission", "hq_city" => "Austin" }
    Candidate.create!(source:, kind: "organization", status: "rejected", payload:, quote: "q")
    Candidate.create!(source:, kind: "organization", status: "needs_review", payload: { "name" => "Acme Fission", "hq_city" => "Dallas" }, quote: "q")
    earlier = plugin.earlier_claims(source).to_a
    assert_equal 1, earlier.size, "only decisions are held back"
    assert plugin.waiting_claim({ kind: "organization", payload: }, earlier), "the same proposal stays rejected"
    assert_nil plugin.waiting_claim({ kind: "organization", payload: payload.merge("hq_city" => "Houston") }, earlier)
  end

  test "a click's re-read keeps to 13 pages counting those already waiting, and the description page goes first (#758, Copilot)" do
    @company.update_columns(enrich_requested_at: Time.current, enrich_deep: true)
    waiting = (1..10).map { |n| Source.create!(url: "https://www.acmefission.com/new#{n}", source_kind: "company_pages", enrich_organization_id: @company.id, crawl_status: "ok", content_text: "<p>#{n}</p>", content_sha256: "n#{n}") }
    old = (1..8).map { |n| Source.create!(url: "https://www.acmefission.com/old#{n}", source_kind: "company_pages", enrich_organization_id: @company.id, crawl_status: "ok", content_text: "<p>#{n}</p>", content_sha256: "o#{n}", extracted_sha256: "o#{n}", extracted_rows_sha256: "o#{n}", fetched_at: n.days.ago) }
    about = Source.create!(url: ABOUT, source_kind: "company_pages", enrich_organization_id: @company.id, crawl_status: "ok", content_text: "<p>About</p>", content_sha256: "ab",
      extracted_sha256: "ab", extracted_rows_sha256: "ab", fetched_at: 90.days.ago)
    plugin = DataQuality::Plugins::CompanyPages.new(gap_fill: 0)
    marked = plugin.send(:reread_own_pages, @company.id)
    total_pending = Source.where(id: waiting.map(&:id) + old.map(&:id) + [ about.id ], extracted_sha256: nil).count
    assert_equal 13, total_pending, "10 waiting + 3 more"
    assert_equal 3, marked
    assert_nil about.reload.extracted_sha256, "the About page is read though it is the oldest"
  end

  test "a link quote as written (single-quoted too) is checked on the stored page and shown to the verifier; other quotes stay visible-text (#758, Copilot)" do
    html = %(<html><body><a href='https://www.moltexfoo.com/'>Moltex</a><p>Hello</p></body></html>)
    page = Source.create!(url: "https://moltexfooltd.com", source_kind: "company_pages", crawl_status: "ok", content_text: html, content_sha256: "h")
    plugin = DataQuality::Plugins::CompanyPages.new(gap_fill: 0, llm: FakeLLM.new({}))
    quote = plugin.send(:other_site_links, "Moltex Foo", page).first.last
    assert_equal "href='https://www.moltexfoo.com/'", quote
    assert plugin.quote_in_source?(page, quote)
    assert_includes plugin.verification_context(page, quote), "Moltex</a>"
    assert_not plugin.quote_in_source?(page, "href='https://elsewhere.com/'")
    assert plugin.quote_in_source?(page, "Hello"), "visible text as before"
  end

  test "a followed site another company's request holds tonight waits; the search rests a week (#758, Copilot)" do
    page = Source.create!(url: "https://moltexfooltd.com", source_kind: "company_pages", crawl_status: "ok", content_sha256: "h",
      content_text: %(<html><body><a href="https://www.moltexfoo.com/">Moltex</a></body></html>))
    read = []
    plugin = DataQuality::Plugins::CompanyPages.new(gap_fill: 0, llm: FakeLLM.new({}))
    plugin.define_singleton_method(:read_site) { |id, url, _stats| read << [ id, url ] }
    other = Organization.create!(name: "Other Co", verification_status: "verified", verified_by: "human:tosin")
    @company.update_columns(name: "Moltex Foo")
    stats = { "pages" => 0 }
    # The map is keyed as Source stores addresses (no trailing slash), so the link's slash doesn't hide the holder.
    assert_equal :defer, plugin.send(:follow_other_sites, @company.id, page, stats, search: false, read_for: { "https://www.moltexfoo.com" => other.id })
    assert_empty read
    assert_equal 1, stats["deferred_shared_website"]
    plugin.send(:follow_other_sites, @company.id, page, stats, search: false, read_for: {})
    assert_equal [ [ @company.id, "https://www.moltexfoo.com/" ] ], read

    bare = Source.create!(url: "https://nolinks.example", source_kind: "company_pages", crawl_status: "ok", content_text: "<html><body>Hi</body></html>", content_sha256: "n")
    CrawlRun.create!(source_kind: "lead_finder", stage: "crawl", status: "succeeded", started_at: 1.day.ago, stats: { "site_for" => @company.id })
    plugin.instance_variable_set(:@site_finder, DataQuality::Plugins::LeadFinder.new)
    assert_nil plugin.send(:follow_other_sites, @company.id, bare, { "pages" => 0 }, search: true, read_for: {}), "searched yesterday: not again"
  end

  test "a followed site's readable page states the description over the saved site's thin pages; a blank domain matches no one's pages (#758, Copilot)" do
    thin = Source.create!(url: "https://www.acmefission.com/about", source_kind: "company_pages", crawl_status: "ok", enrich_organization_id: @company.id,
      content_text: "<html><body><p>Loading</p></body></html>", content_sha256: "t")
    rich = Source.create!(url: "https://www.acmefission.io/", source_kind: "company_pages", crawl_status: "ok", enrich_organization_id: @company.id,
      content_text: "<html><body><p>#{'Acme Fission designs small reactors. ' * 30}</p></body></html>", content_sha256: "r")
    stray = Source.create!(url: "https://stray.example/", source_kind: "company_pages", crawl_status: "ok", enrich_organization_id: nil, domain: nil,
      content_text: "<html><body><p>#{'Stray. ' * 200}</p></body></html>", content_sha256: "s")
    plugin = DataQuality::Plugins::CompanyPages.new(gap_fill: 0)
    assert_equal rich.id, plugin.send(:description_page_id, @company.id, "acmefission.com"), "not the thin About page"
    assert_equal rich.id, plugin.send(:description_page_id, @company.id, nil), "a company with no domain doesn't take pages that have none"
    assert_not_equal stray.id, plugin.send(:description_page_id, @company.id, "")
    assert_equal [ true, false ], [ thin, rich ].map { |page| plugin.send(:thin_home?, page) }
  end

  test "a guessed address that answers 200 with a not-found page never wins the description page; a blank domain takes no one's pages (#758, Copilot)" do
    home = Source.create!(url: HOME_KEY, source_kind: "company_pages", crawl_status: "ok", enrich_organization_id: @company.id, content_sha256: "h",
      content_text: "<html><body><p>#{'Acme Fission designs small reactors. ' * 25}</p></body></html>")
    missing = Source.create!(url: "https://www.acmefission.com/about", source_kind: "company_pages", crawl_status: "ok", enrich_organization_id: @company.id, content_sha256: "m",
      content_text: "<html><head><title>Page not found</title></head><body><h1>Oops</h1><p>We couldn't find that page.</p></body></html>")
    stray = Source.create!(url: "https://stray.example/", source_kind: "company_pages", crawl_status: "ok", enrich_organization_id: nil, domain: nil, content_sha256: "s",
      content_text: "<html><body><p>#{'Stray. ' * 200}</p></body></html>")
    plugin = DataQuality::Plugins::CompanyPages.new(gap_fill: 0)
    assert_equal home.id, plugin.send(:description_page_id, @company.id, "acmefission.com"), "the About address is an error page"
    assert plugin.send(:description_page?, home, @company)
    assert_not plugin.send(:description_page?, missing, @company)
    assert_not_equal stray.id, plugin.send(:description_page_id, @company.id, nil)
    assert_not_equal stray.id, plugin.send(:description_page_id, @company.id, "")
  end

  test "a link on an image-only home page still proposes the other site, with no model call; data-href is not href; a slash or none is one site (#758, Copilot)" do
    page = Source.create!(url: "https://moltexfooltd.com", source_kind: "company_pages", crawl_status: "ok", content_sha256: "i", enrich_organization_id: @company.id,
      content_text: %(<html><body><a href="https://www.moltexfoo.com/"><img src="logo.png"></a></body></html>))
    @company.update_columns(name: "Moltex Foo", website: "https://moltexfooltd.com/", domain: "moltexfooltd.com")
    boom = Object.new
    boom.define_singleton_method(:structured) { |**| raise "no model call for a page with no text" }
    claims = DataQuality::Plugins::CompanyPages.new(gap_fill: 0, llm: boom).extract(page, nil)
    assert_equal [ "https://www.moltexfoo.com" ], claims.map { |claim| claim[:payload]["website"] }

    tricky = Source.new(url: "https://moltexfooltd.com", crawl_status: "ok", final_url: "https://moltexfooltd.com",
      content_text: %(<a data-href="https://www.moltexfoo.com/" href="https://partner.example/">x</a>))
    plugin = DataQuality::Plugins::CompanyPages.new(gap_fill: 0, llm: FakeLLM.new({}))
    assert_empty plugin.send(:other_site_links, "Moltex Foo", tricky), "the real href is partner.example"
    assert_equal plugin.send(:site_key, "https://www.moltexfoo.com/"), plugin.send(:site_key, "https://www.moltexfoo.com")
  end

  test "a site another request holds waits for the next run; a searched one is proposed, not read (#758, Copilot)" do
    page = Source.create!(url: "https://moltexfooltd.com", source_kind: "company_pages", crawl_status: "ok", content_sha256: "h",
      content_text: %(<html><body><a href="https://www.moltexfoo.com/">Moltex</a></body></html>))
    other = Organization.create!(name: "Other Co", verification_status: "verified", verified_by: "human:tosin")
    @company.update_columns(name: "Moltex Foo")
    read = []
    plugin = DataQuality::Plugins::CompanyPages.new(gap_fill: 0, llm: FakeLLM.new({}))
    plugin.define_singleton_method(:read_site) { |id, url, _stats| read << [ id, url ] }
    held = { "https://www.moltexfoo.com" => other.id }
    assert_equal :defer, plugin.send(:follow_other_sites, @company.id, page, { "pages" => 0 }, search: false, read_for: held)
    assert_empty read

    bare = Source.create!(url: "https://nolinks.example", source_kind: "company_pages", crawl_status: "ok", content_text: "<html><body>Hi</body></html>", content_sha256: "n")
    finder = Class.new do
      define_method(:searched_recently?) { |_id| false }
      define_method(:search_field) { |*| [ :failed, [] ] }
      define_method(:find_site) { |_id, _name| Struct.new(:outcome, :website).new(:proposed, "https://www.moltexfoo.com/") }
    end.new
    plugin.instance_variable_set(:@site_finder, finder)
    assert_nil plugin.send(:follow_other_sites, @company.id, bare, { "pages" => 0 }, search: true, read_for: held), "proposed by the finder; not read tonight, and no second search"
    assert_empty read
  end

  test "a click that still lacks fields searches the web for each, once a week, within the day's click limit; found pages are read for the company (#1030)" do
    stub_request(:get, HOME).to_return(body: "<html><body><p>#{'Acme Fission builds reactors. ' * 30}</p></body></html>", headers: { "Content-Type" => "text/html" })
    @company.update_columns(enrich_requested_at: Time.current, enrich_deep: true)
    stub_request(:get, "https://news.example/robots.txt").to_return(status: 404)
    stub_request(:get, "https://news.example/acme-hq").to_return(body: "<html><body><p>Acme Fission is based in Austin.</p></body></html>", headers: { "Content-Type" => "text/html" })
    queries = []
    finder = DataQuality::Plugins::LeadFinder.new(search: ->(query) { queries << query; [ "https://www.linkedin.com/company/acme", "https://news.example/acme-hq" ] }, sleeper: ->(_) { })
    crawl = -> { DataQuality::Plugins::CompanyPages.new(gap_fill: 0, site_finder: finder, fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { })).crawl(nil) }
    stats = crawl.call

    assert_equal [ '"Acme Fission" nuclear company', '"Acme Fission" headquarters' ], queries
    assert_equal 2, stats["field_searches"]
    assert_equal 2, CrawlRun.where(source_kind: "lead_finder").where("stats ? 'brave_enrich_searches'").count
    assert_equal [ "click" ], CrawlRun.where("stats ? 'brave_enrich_searches'").map { |run| run.stats["source"] }.uniq
    assert_equal @company.id, Source.find_by!(url: "https://news.example/acme-hq").enrich_organization_id
    assert_not_requested :get, %r{linkedin}

    @company.update_columns(enrich_requested_at: Time.current, enrich_deep: true)
    crawl.call
    assert_equal 2, queries.size, "each field rests a week"
  end

  test "the click searches stop at their own daily limit, and never hold the click (#1030)" do
    stub_request(:get, HOME).to_return(body: "<html><body><p>#{'Acme Fission builds reactors. ' * 30}</p></body></html>", headers: { "Content-Type" => "text/html" })
    @company.update_columns(enrich_requested_at: Time.current, enrich_deep: true)
    queries = []
    finder = DataQuality::Plugins::LeadFinder.new(search: ->(query) { queries << query; [] }, sleeper: ->(_) { })
    ENV["ENRICH_SEARCHES_PER_DAY"] = "1"
    stats = DataQuality::Plugins::CompanyPages.new(gap_fill: 0, site_finder: finder, fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { })).crawl(nil)
    assert_equal 1, queries.size
    assert_equal 1, stats["field_search_capped"]
    assert @company.reload.enriched_at, "the click is answered; the cap only skips the search"
    assert_equal 0, CrawlRun.where("stats ? 'brave_searches'").count, "the nightly finder's own limit is untouched"
  ensure
    ENV.delete("ENRICH_SEARCHES_PER_DAY")
  end

  test "a page found by a search gives a company's basics only; its deals and links stay with its own pages and official records (#1030)" do
    html = "<html><body><p>Acme Fission Inc. designs small modular reactors.</p><p>Headquartered in Austin, Texas.</p><p>Acme Fission supplies fuel to Bright Power.</p></body></html>"
    news = Source.create!(url: "https://news.example/acme", source_kind: "company_pages", crawl_status: "ok", content_text: html, content_sha256: "n", enrich_organization_id: @company.id)
    CrawlRun.create!(source_kind: "lead_finder", stage: "crawl", status: "succeeded", finished_at: Time.current, stats: { "brave_enrich_searches" => 1, "urls" => [ news.url ] })
    found = { "description" => { "value" => "Acme Fission Inc. designs small modular reactors.", "quote" => "Acme Fission Inc. designs small modular reactors." },
      "hq_city" => { "value" => "Austin", "quote" => "Headquartered in Austin, Texas." }, "hq_state" => nil, "founded_year" => nil, "legal_name" => nil,
      "roles" => [], "technologies" => [ { "key" => "smr", "quote" => "small modular reactors" } ],
      "links" => [ { "other" => "Bright Power", "other_is" => "company", "verb" => "supplies", "company_first" => true, "quote" => "Acme Fission supplies fuel to Bright Power." } ] }
    plugin = DataQuality::Plugins::CompanyPages.new(llm: FakeLLM.new(found))

    assert_equal %w[organization organization organization_technology], plugin.extract(news, nil).map { |claim| claim[:kind] }.sort
    # The same page, not recorded as found by a search, is the company's own: links stay.
    own = Source.create!(url: "https://own.example/acme", source_kind: "company_pages", crawl_status: "ok", content_text: html, content_sha256: "o", enrich_organization_id: @company.id)
    assert_includes plugin.extract(own, nil).map { |claim| claim[:kind] }, "relationship"
  end

  # A finder that answers each field search with these results.
  def field_finder(status, urls, asked: [])
    Class.new do
      define_method(:searched_recently?) { |_id| false }
      define_method(:find_sites) { |**| {} }
      define_method(:find_site) { |_id, _name| Struct.new(:outcome, :website).new(:not_found, nil) }
      define_method(:search_field) { |id, field, _query| asked << [ id, field ]; [ status, urls ] }
    end.new
  end

  test "a click on a company with no confirmed website still searches for its missing fields; a rested field's results are read again (#1030, Copilot)" do
    @company.update_columns(website: nil, domain: nil, enrich_requested_at: Time.current, enrich_deep: true)
    stub_request(:get, "https://news.example/robots.txt").to_return(status: 404)
    stub_request(:get, "https://news.example/acme-hq").to_return(body: "<html><body><p>Acme Fission is based in Austin.</p></body></html>", headers: { "Content-Type" => "text/html" })
    asked = []
    stats = DataQuality::Plugins::CompanyPages.new(gap_fill: 0, site_finder: field_finder(:rested, [ "https://news.example/acme-hq" ], asked:),
      fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { })).crawl(nil)

    assert_equal [ [ @company.id, "description" ], [ @company.id, "hq_city" ] ], asked
    assert_equal @company.id, Source.find_by!(url: "https://news.example/acme-hq").enrich_organization_id
    assert_equal 1, stats["site_clicks"]
    assert_nil stats["field_searches"], "a rested field isn't a new paid search"
  end

  test "a result another request holds tonight defers this one, keeping its results for the retry; one a plugin already holds is left alone; found pages stop at the day's budget (#1030, Copilot)" do
    other = Organization.create!(name: "Other Co", verification_status: "verified", verified_by: "human:tosin")
    plugin = DataQuality::Plugins::CompanyPages.new(gap_fill: 0, site_finder: field_finder(:ok, [ "https://news.example/shared" ]), llm: FakeLLM.new({}),
      fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { }))
    stats = { "pages" => 0 }
    assert_equal :defer, plugin.send(:search_fields, @company.id, stats, read_for: { "https://news.example/shared" => other.id })
    assert_equal 1, stats["deferred_shared_website"]
    assert_not Source.exists?(url: "https://news.example/shared")

    # A result a wire release already holds is its own plugin's; Enrich doesn't take it over.
    Source.create!(url: "https://news.example/shared", source_kind: "wire_press", crawl_status: "ok", content_text: "x", content_sha256: "w")
    stats = { "pages" => 0 }
    assert_nil plugin.send(:search_fields, @company.id, stats, read_for: {})
    assert_equal "wire_press", Source.find_by!(url: "https://news.example/shared").source_kind
    assert_nil Source.find_by!(url: "https://news.example/shared").enrich_organization_id
    assert_equal 0, stats["pages"]

    # The day's deep-read budget spent: no more found pages.
    CrawlRun.create!(source_kind: "company_pages", stage: "crawl", status: "succeeded", finished_at: Time.current,
      stats: { "deep_sources" => DataQuality::Plugins::CompanyPages::DEEP_SOURCES_PER_DAY })
    over = DataQuality::Plugins::CompanyPages.new(gap_fill: 0, site_finder: field_finder(:ok, [ "https://news.example/another" ]), fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { }))
    stats = { "pages" => 0 }
    over.send(:search_fields, @company.id, stats, read_for: {})
    assert_equal 2, stats["search_pages_over_budget"]
    assert_not_requested :get, "https://news.example/another"
  end

  test "a click search that fails on the network answers the click and says so (#1030, Copilot)" do
    @company.update_columns(enrich_requested_at: Time.current, enrich_deep: true)
    stub_request(:get, HOME).to_return(body: "<html><body><p>#{'Acme Fission builds reactors. ' * 30}</p></body></html>", headers: { "Content-Type" => "text/html" })
    finder = DataQuality::Plugins::LeadFinder.new(search: ->(_) { raise SocketError, "dns" }, sleeper: ->(_) { })
    stats = DataQuality::Plugins::CompanyPages.new(gap_fill: 0, site_finder: finder, fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { })).crawl(nil)
    assert_equal 1, stats["field_search_failed"]
    assert @company.reload.enriched_at
  end

  test "a description found by a search is kept though the company's own About page is its description page (#1030, Copilot)" do
    html = "<html><body><p>Acme Fission Inc. designs small modular reactors.</p></body></html>"
    Source.create!(url: ABOUT, source_kind: "company_pages", crawl_status: "ok", content_text: html, content_sha256: "a", enrich_organization_id: @company.id)
    news = Source.create!(url: "https://news.example/acme", source_kind: "company_pages", crawl_status: "ok", content_text: html, content_sha256: "n", enrich_organization_id: @company.id)
    CrawlRun.create!(source_kind: "lead_finder", stage: "crawl", status: "succeeded", finished_at: Time.current, stats: { "brave_enrich_searches" => 1, "urls" => [ news.url ] })
    found = { "description" => { "value" => "Acme Fission Inc. designs small modular reactors.", "quote" => "Acme Fission Inc. designs small modular reactors." },
      "hq_city" => nil, "hq_state" => nil, "founded_year" => nil, "legal_name" => nil, "roles" => [], "technologies" => [] }
    plugin = DataQuality::Plugins::CompanyPages.new(llm: FakeLLM.new(found))
    assert_equal [ "description" ], plugin.extract(news, nil).map { |claim| claim[:payload].keys - [ "name" ] }.flatten
  end

  test "a click on a company with a gap reads its own pages again though unchanged; one with none keeps them (#758)" do
    @company.update_columns(enrich_requested_at: Time.current, enrich_deep: true)
    plugin = -> { DataQuality::Plugins::CompanyPages.new(gap_fill: 0, fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { })) }
    plugin.call.crawl(nil)
    pages = Source.where(url: [ HOME_KEY, ABOUT ])
    # Extracted as it is now (a thin page's rows hash is its own, so a new version isn't read again by itself).
    pages.each { |page| page.update!(extracted_sha256: "x", extracted_rows_sha256: plugin.call.rows_sha256(page)) }

    # No gap: the pages stay extracted.
    @company.update_columns(description: "Designs reactors.", hq_city: "Austin, TX", enrich_requested_at: Time.current, enrich_deep: true)
    stats = plugin.call.crawl(nil)
    assert_nil stats["gap_rereads"]
    assert_equal [ "x" ], pages.pluck(:extracted_sha256).uniq

    # A gap: both pages are marked to be read again, with both hashes.
    @company.update_columns(hq_city: nil, enrich_requested_at: Time.current, enrich_deep: true)
    stats = plugin.call.crawl(nil)
    assert_equal 2, stats["gap_rereads"]
    assert_equal [ nil ], pages.reload.pluck(:extracted_sha256).uniq
    assert_equal [ nil ], pages.pluck(:extracted_rows_sha256).uniq
    assert_equal({ @company.id => stats["by_company"][@company.id] }, stats["by_company"])
  end

  test "a thin site that names its company's other site: that site is read for it, and proposed as its website (#758)" do
    thin = %(<html><body><a href="https://www.moltexfoo.com/">Moltex</a><a href="https://www.linkedin.com/company/moltex">LinkedIn</a></body></html>)
    parent = Organization.create!(name: "Moltex Foo", website: "https://moltexfooltd.com/", domain: "moltexfooltd.com", verification_status: "verified", verified_by: "human:tosin",
      enrich_requested_at: Time.current, enrich_deep: true)
    stub_request(:get, %r{\Ahttps://moltexfooltd\.com/(robots\.txt|sitemap\.xml|about|about-us|contact|contact-us|company)\z}).to_return(status: 404)
    stub_request(:get, "https://moltexfooltd.com/").to_return(body: thin, headers: { "Content-Type" => "text/html" })
    stub_request(:get, %r{\Ahttps://www\.moltexfoo\.com/(robots\.txt|sitemap\.xml)\z}).to_return(status: 404)
    stub_request(:get, "https://www.moltexfoo.com/").to_return(body: "<html><body><p>Moltex Foo builds molten salt reactors.</p></body></html>", headers: { "Content-Type" => "text/html" })
    @company.update_columns(website: nil, domain: nil)

    stats = DataQuality::Plugins::CompanyPages.new(gap_fill: 0, fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { })).crawl(nil)
    assert_equal 1, stats["other_sites"]
    assert_requested :get, "https://www.moltexfoo.com/"
    assert_not_requested :get, %r{linkedin}
    assert_equal parent.id, Source.find_by!(url: "https://www.moltexfoo.com").enrich_organization_id

    claims = DataQuality::Plugins::CompanyPages.new(gap_fill: 0, llm: FakeLLM.new({})).extract(Source.find_by!(url: "https://moltexfooltd.com"), nil)
    website = claims.find { |claim| claim[:payload].key?("website") }
    assert_equal({ "name" => "Moltex Foo", "website" => "https://www.moltexfoo.com" }, website[:payload])
    assert_equal 'href="https://www.moltexfoo.com/"', website[:quote]
  end

  test "a thin site that names no other site of its company is searched for once, within the search's daily limit (#758)" do
    Source.where(url: [ HOME_KEY, ABOUT ]).delete_all
    stub_request(:get, HOME).to_return(body: "<html><body><p>Hi.</p></body></html>", headers: { "Content-Type" => "text/html" })
    @company.update_columns(enrich_requested_at: Time.current, enrich_deep: true)
    asked = []
    finder = Class.new do
      define_method(:initialize) { |asked| @asked = asked }
      define_method(:find_sites) { |**| {} }
      define_method(:searched_recently?) { |_id| false }
      define_method(:search_field) { |*| [ :failed, [] ] }
      define_method(:find_site) { |id, name| @asked << [ id, name ]; Struct.new(:outcome, :website).new(:retry, nil) }
    end.new(asked)
    stats = DataQuality::Plugins::CompanyPages.new(gap_fill: 0, site_finder: finder, fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { })).crawl(nil)
    assert_equal [ [ @company.id, "Acme Fission" ] ], asked
    assert_equal 1, stats["site_retries"]
    assert_nil @company.reload.enriched_at, "the search couldn't be asked: the click stays waiting for the next run (Copilot)"
    assert_equal 0, stats["companies"]
  end

  test "a click on Enrich reads deeper: up to #{DataQuality::Plugins::CompanyPages::DEEP_PAGES} own pages, news and partners first, and stored sources naming it again (#758)" do
    links = (1..14).map { |n| %(<a href="/products/p#{n}">Product #{n}</a>) }.join + %(<a href="/media">News</a><a href="/partners">Partners</a>)
    stub_request(:get, HOME).to_return(body: "<html><body>#{links}<p>Acme Fission Inc. designs small modular reactors.</p></body></html>", headers: { "Content-Type" => "text/html" })
    stub_request(:get, %r{\Ahttps://www\.acmefission\.com/(products|media|partners)}).to_return(body: PAGE, headers: { "Content-Type" => "text/html" })
    @company.aliases.find_or_create_by!(alias: "Acme Fission")
    naming = Source.create!(url: "https://www.prnewswire.com/news-releases/acme-1.html", source_kind: "wire_press", crawl_status: "ok",
      content_text: "<p>Acme Fission signs a fuel deal.</p>", content_sha256: "a", extracted_sha256: "a", extracted_rows_sha256: "a")
    @company.aliases.find_or_create_by!(alias: "AFX")
    by_acronym = Source.create!(url: "https://www.prnewswire.com/news-releases/afx-1.html", source_kind: "wire_press", crawl_status: "ok",
      content_text: "<p>AFX signs a deal.</p>", content_sha256: "c", extracted_sha256: "c", extracted_rows_sha256: "c")
    lowercase = Source.create!(url: "https://www.prnewswire.com/news-releases/afx-2.html", source_kind: "wire_press", crawl_status: "ok",
      content_text: "<p>The afx ratio.</p>", content_sha256: "d", extracted_sha256: "d")
    other = Source.create!(url: "https://www.prnewswire.com/news-releases/other-1.html", source_kind: "wire_press", crawl_status: "ok",
      content_text: "<p>Acme Fissionable Corp news.</p>", content_sha256: "b", extracted_sha256: "b")
    @company.update_columns(enrich_requested_at: Time.current)

    stats = DataQuality::Plugins::CompanyPages.new(gap_fill: 0, fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { }), directory: DeepDirectory.new).crawl(nil)
    assert_equal 1 + DataQuality::Plugins::CompanyPages::DEEP_PAGES, stats["pages"]
    assert_requested :get, "https://www.acmefission.com/media" # its link text says News: first
    assert_requested :get, "https://www.acmefission.com/partners"
    assert_equal 2, stats["deep_sources"]
    assert_nil naming.reload.extracted_sha256, "read again tonight"
    assert_nil naming.extracted_rows_sha256, "both hashes, so Extract can't skip it as unchanged"
    assert_nil by_acronym.reload.extracted_sha256, "a short capital alias, as written"
    assert_equal "d", lowercase.reload.extracted_sha256, "not the alias in lower case"
    assert_equal "b", other.reload.extracted_sha256, "a longer name isn't this company"

    naming.update_columns(extracted_sha256: "a", extracted_rows_sha256: "a")
    CrawlRun.create!(source_kind: "company_pages", stage: "crawl", status: "succeeded",
      stats: { "deep_sources" => DataQuality::Plugins::CompanyPages::DEEP_SOURCES_PER_DAY })
    @company.update_columns(enrich_requested_at: Time.current)
    again = DataQuality::Plugins::CompanyPages.new(gap_fill: 0, fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { }), directory: DeepDirectory.new).crawl(nil)
    assert_equal 0, again["deep_sources"], "today's #{DataQuality::Plugins::CompanyPages::DEEP_SOURCES_PER_DAY} are used: tomorrow"
    assert_equal "a", naming.reload.extracted_sha256
  end

  test "a JavaScript home page: its page data is read, and its sitemap gives the About page (#802)" do
    js = "<html><head><meta name=\"description\" content=\"Acme Fission Inc. designs small modular reactors.\">" \
      "<script id=\"__NEXT_DATA__\" type=\"application/json\">{\"props\":{\"tagline\":\"Headquartered in Austin, Texas since 2019\"}}</script>" \
      "</head><body><div id=\"root\"></div></body></html>"
    stub_request(:get, HOME).to_return(body: js, headers: { "Content-Type" => "text/html" })
    stub_request(:get, "https://www.acmefission.com/sitemap.xml").to_return(body: "<?xml version=\"1.0\"?><urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">" \
      "<url><loc>https://www.acmefission.com/about</loc></url><url><loc>https://other.com/about</loc></url></urlset>", headers: { "Content-Type" => "application/xml" })
    @company.update_columns(enrich_requested_at: Time.current)
    DataQuality::Plugins::CompanyPages.new(gap_fill: 0, fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { })).crawl(nil)
    assert_requested :get, ABOUT

    home = Source.find_by!(url: HOME_KEY)
    plugin = DataQuality::Plugins::CompanyPages.new
    assert plugin.quote_in_source?(home, "Acme Fission Inc. designs small modular reactors.")
    assert plugin.quote_in_source?(home, "Headquartered in Austin, Texas since 2019")
    assert_empty plugin.extract(Source.find_by!(url: "https://www.acmefission.com/sitemap.xml"), nil)
    assert_equal "https://www.acmefission.com/about", Source.find_by!(url: "https://www.acmefission.com/sitemap.xml").content_text,
      "only the kept addresses are stored, never the whole sitemap (Infra)"

    found = { "hq_city" => { "value" => "Austin", "quote" => "Headquartered in Austin, Texas since 2019" } }
    claim = DataQuality::Plugins::CompanyPages.new(llm: FakeLLM.new(found)).extract(home, nil).find { |c| c[:payload].key?("hq_city") }
    assert_equal DataQuality::Plugins::CompanyPages::PAGE_DATA_NOTE, claim[:notes], "DQ can tell a page-data quote apart"
  end

  test "thin pages: read again once for the new version; namespaced sitemaps; only https same-host sitemap pages; twitter:title (Copilot)" do
    js = "<html><head><meta name=\"twitter:title\" content=\"Acme Fission builds reactors for remote sites\"></head><body><div id=\"root\"></div></body></html>"
    stub_request(:get, HOME).to_return(body: js, headers: { "Content-Type" => "text/html" })
    stub_request(:get, "https://www.acmefission.com/sitemap.xml").to_return(body: "<?xml version=\"1.0\"?><sm:urlset xmlns:sm=\"http://www.sitemaps.org/schemas/sitemap/0.9\">" \
      "<sm:url><sm:loc>https://www.acmefission.com/about</sm:loc></sm:url><sm:url><sm:loc>//www.acmefission.com/company</sm:loc></sm:url>" \
      "<sm:url><sm:loc>ftp://www.acmefission.com/about-us</sm:loc></sm:url></sm:urlset>", headers: { "Content-Type" => "application/xml" })
    @company.update_columns(enrich_requested_at: Time.current)
    plugin = DataQuality::Plugins::CompanyPages.new(gap_fill: 0, fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { }))
    plugin.crawl(nil)
    assert_requested :get, ABOUT
    home = Source.find_by!(url: HOME_KEY)
    assert plugin.quote_in_source?(home, "Acme Fission builds reactors for remote sites")

    home.update_columns(extracted_sha256: home.content_sha256, extracted_rows_sha256: home.content_sha256, fetched_at: 2.days.ago)
    @company.update_columns(enrich_requested_at: Time.current)
    plugin.crawl(nil)
    assert_nil home.reload.extracted_sha256, "extracted before the page-data version: read again"
  end

  test "Enrich clicked on a company with no website looks for its site now and reads it in the same run (#1084)" do
    bare = Organization.create!(name: "Acme Fission Three", verification_status: "pending", enrich_requested_at: Time.current, enrich_deep: true)
    outcome = DataQuality::Plugins::LeadFinder::Outcome.new(outcome: :proposed, candidate_id: nil, organization_id: bare.id, name: bare.name,
      website: HOME, reason: nil, found: {})
    asked = []
    finder = Object.new.tap do |f|
      f.define_singleton_method(:find_site) { |id, name| asked << [ id, name ]; outcome }
      f.define_singleton_method(:search_field) { |*| [ :failed, [] ] }
    end
    stats = DataQuality::Plugins::CompanyPages.new(gap_fill: 0, site_finder: finder, fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { })).crawl(nil)
    assert_equal [ [ bare.id, "Acme Fission Three" ] ], asked
    assert_equal 1, stats["site_clicks"]
    assert_equal 1, stats["sites_read"]
    assert_equal bare.id, Source.find_by!(url: HOME_KEY).enrich_organization_id, "its pages are read for the company"
    assert bare.reload.enriched_at, "the request is answered"

    # Nothing asked again once it's answered.
    asked.clear
    DataQuality::Plugins::CompanyPages.new(gap_fill: 0, site_finder: finder, fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { })).crawl(nil)
    assert_empty asked
  end

  test "a site search that finds nothing answers the click without reading; one held back by a limit waits for the next run (#1084)" do
    none = Organization.create!(name: "Nowhere Fission", verification_status: "pending", enrich_requested_at: Time.current)
    waits = Organization.create!(name: "Later Fission", verification_status: "pending", enrich_requested_at: Time.current + 1.second)
    result = ->(kind, org) { DataQuality::Plugins::LeadFinder::Outcome.new(outcome: kind, candidate_id: nil, organization_id: org.id, name: org.name, website: nil, reason: "x", found: {}) }
    finder = Object.new.tap do |f|
      f.define_singleton_method(:find_site) { |id, _name| id == none.id ? result.call(:unconfirmed, none) : result.call(:retry, waits) }
    end
    stats = DataQuality::Plugins::CompanyPages.new(gap_fill: 0, site_finder: finder, fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { })).crawl(nil)
    assert_equal 1, stats["site_clicks"]
    assert_equal 1, stats["site_retries"]
    assert_nil stats["sites_read"]
    assert none.reload.enriched_at
    assert_nil waits.reload.enriched_at, "still waiting"
  end

  test "a clicked company's site is read deep, shared with no other request, and not searched twice in one run (#1084, Copilot)" do
    twin_a = Organization.create!(name: "Acme Fission Four", verification_status: "pending", enrich_requested_at: Time.current, enrich_deep: true)
    twin_b = Organization.create!(name: "Acme Fission Five", verification_status: "pending", enrich_requested_at: Time.current + 1.second)
    outcome = ->(org) { DataQuality::Plugins::LeadFinder::Outcome.new(outcome: :proposed, candidate_id: nil, organization_id: org.id, name: org.name, website: HOME, reason: nil, found: {}) }
    searches = []
    finder = Object.new.tap do |f|
      f.define_singleton_method(:find_site) { |id, name| searches << id; outcome.call(Organization.find(id)) }
      f.define_singleton_method(:find_sites) { { twin_a.id => outcome.call(twin_a) } }
      f.define_singleton_method(:search_field) { |*| [ :failed, [] ] }
    end
    # The nightly pass searched twin_a; the click reuses that outcome. twin_b resolves to the same site and waits.
    stats = DataQuality::Plugins::CompanyPages.new(gap_fill: 1, site_finder: finder, fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { })).crawl(nil)
    assert_equal [ twin_b.id ], searches, "twin_a was not searched a second time"
    assert_equal 1, stats["deep"], "a click's deep read"
    assert_equal 1, stats["deferred_shared_website"]
    assert_equal twin_a.id, Source.find_by!(url: HOME_KEY).enrich_organization_id, "the first company keeps its page"
    assert twin_a.reload.enriched_at
    assert_nil twin_b.reload.enriched_at, "the later request stays unanswered"
  end

  test "a pending company's site found tonight is read tonight, so its category is proposed before anyone approves the site (PM, 19 Nov)" do
    pending = Organization.create!(name: "Acme Fission Two")
    outcome = DataQuality::Plugins::LeadFinder::Outcome.new(outcome: :proposed, candidate_id: nil, organization_id: nil, name: "Acme Fission Two",
      website: HOME, reason: nil, found: {})
    finder = Object.new.tap { |f| f.define_singleton_method(:find_sites) { { pending.id => outcome } } }
    stats = DataQuality::Plugins::CompanyPages.new(gap_fill: 1, site_finder: finder, fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { })).crawl(nil)
    assert_equal 1, stats["sites_read"]
    assert_equal pending.id, Source.find_by!(url: HOME_KEY).enrich_organization_id, "read for the pending company"

    found = { "roles" => [ { "key" => "reactor_vendor", "quote" => "designs small modular reactors" } ] }
    roles = DataQuality::Plugins::CompanyPages.new(llm: FakeLLM.new(found)).extract(Source.find_by!(url: ABOUT), nil).select { |c| c[:kind] == "organization_role" }
    assert_equal [ "reactor_vendor" ], roles.map { |c| c[:payload]["role"] }, "its category, proposed the same night"
  end
  RECORD = "https://api.usaspending.gov/api/v2/recipient/0abc-12-R/?enrich=1".freeze

  def usaspending_record(name: "ACME FISSION, INC.", parent: "ACME FISSION, INC.", city: "AUSTIN", state: "TX", country: "USA")
    stub_request(:post, DataQuality::Plugins::CompanyPages::USASPENDING_SEARCH).to_return(body: { results: [ { id: "0abc-12-R", name: } ] }.to_json)
    stub_request(:get, RECORD).to_return(body: { name:, parent_name: parent, location: { city_name: city, state_code: state, country_code: country } }.to_json,
      headers: { "Content-Type" => "application/json" })
  end

  def click_crawl(asked: [])
    @company.update_columns(enrich_requested_at: Time.current, enrich_deep: true)
    DataQuality::Plugins::CompanyPages.new(gap_fill: 0, site_finder: field_finder(:ok, [], asked:), fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { })).crawl(nil)
  end

  test "a click on a company with no headquarters reads its registered address at USAspending.gov, and the web search leaves headquarters to it (#1030 part 3)" do
    usaspending_record
    asked = []
    stats = click_crawl(asked:)

    source = Source.find_by!(url: RECORD)
    assert_equal "company_pages", source.source_kind
    assert_equal @company.id, source.enrich_organization_id
    assert_includes source.content_text, "City: AUSTIN"
    assert_equal [ [ @company.id, "description" ] ], asked
    assert_nil stats["usaspending_not_found"]

    claims = DataQuality::Plugins::CompanyPages.new(gap_fill: 0).extract(source, nil)
    assert_equal [ { "name" => "Acme Fission", "hq_city" => "Austin", "hq_state" => "TX" } ], claims.map { |claim| claim[:payload] }
    assert_equal "Recipient: ACME FISSION, INC.\nAddress: registered address (SAM registration)\nCity: AUSTIN\nState: TX", claims.first[:quote]
    assert DataQuality::Plugins::CompanyPages.new(gap_fill: 0).quote_in_source?(source, claims.first[:quote])
    assert_equal "Official record", SourceType.label(SourceType.for(source.url, @company.domain))
  end

  test "USAspending: a different name, a subsidiary's address, a foreign address or an existing headquarters proposes nothing (#1030 part 3)" do
    usaspending_record(name: "ACME FISSION SERVICES LLC")
    stats = click_crawl
    assert_nil Source.find_by(url: RECORD)
    assert_equal 1, stats["usaspending_not_found"]

    plugin = DataQuality::Plugins::CompanyPages.new(gap_fill: 0)
    { "a parent's" => { parent: "BIG PARENT CORP" }, "a foreign" => { country: "CAN" }, "a PO-less non-state" => { state: "ON" } }.each do |what, options|
      usaspending_record(**options)
      source = Source.find_or_create_by!(url: RECORD) { |row| row.source_kind = "company_pages" }
      source.update!(enrich_organization_id: @company.id)
      DataQuality::Snapshot.take(source, fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { })) { |body| plugin.send(:usaspending_lines, body) }
      assert_empty plugin.extract(source, nil), "#{what} address is not proposed"
      source.update_columns(fetched_at: 2.days.ago)
    end

    usaspending_record
    source = Source.find_by!(url: RECORD)
    DataQuality::Snapshot.take(source, fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { })) { |body| plugin.send(:usaspending_lines, body) }
    assert_equal 1, plugin.extract(source, nil).size
    @company.update_columns(hq_city: "Dallas")
    assert_empty plugin.extract(source, nil), "a headquarters already on file is never replaced"
  end

  test "USAspending is asked only for a company with no headquarters, and a refusal or network error doesn't stop the click (#1030 part 3)" do
    @company.update_columns(hq_city: "Austin", hq_state: "TX")
    click_crawl
    assert_not_requested :post, DataQuality::Plugins::CompanyPages::USASPENDING_SEARCH

    @company.update_columns(hq_city: nil, hq_state: nil)
    stub_request(:post, DataQuality::Plugins::CompanyPages::USASPENDING_SEARCH).to_timeout
    stats = click_crawl
    assert_equal 1, stats["usaspending_error"], "the fetcher reports a timeout as a failed answer"
    assert_equal 1, stats["site_clicks"].to_i + stats["companies"].to_i
  end
end
