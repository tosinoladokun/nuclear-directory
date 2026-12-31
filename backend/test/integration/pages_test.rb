require "test_helper"
require_relative "../support/directory_builders"

class PagesTest < ActionDispatch::IntegrationTest
  include DirectoryBuilders

  test "the privacy page says what analytics records, and that PostHog doesn't store IP addresses (#203)" do
    get privacy_path

    assert_select "meta[name=description][content*=?]", "dead clicks, your country"
    assert_select "h2#counts", "Analytics"
    assert_select "section[aria-labelledby=counts] p", /We use PostHog to see how the site is used\. We record:/
    # Everything analytics records, one item each (Tosin's shorter list, 27 Nov).
    assert_equal [ "Pages viewed and how long they stay open", "Searches and how many results they found", "Links you follow off the site (the domain only)",
      "Clicks on things that don't respond", "How fast pages load",
      "Which homepage version you saw (we're testing two) and what you clicked on it",
      "Your browser and device type",
      "Your country, from your IP address, which also counts unique visitors and picks your homepage version, and isn't stored (IP Geolocation by DB-IP, CC BY 4.0)" ], css_select("section[aria-labelledby=counts] ul > li").map { |item| item.text.strip }
    # #205: the IP counts visitors and gives the country, and isn't stored; #909: it picks the homepage version. The
    # browser and device type are recorded (PostHog's $browser, $os and $device_type, which sanitize keeps; Copilot, #997).
    assert_no_match(/browser are used, without being stored/, response.body)
    # DB-IP asks for its linked credit, and CC BY 4.0 for the licence named with its link (section 3(a)(1)(C)).
    assert_select "section[aria-labelledby=counts] li a[href='https://db-ip.com']", "IP Geolocation by DB-IP"
    assert_select "section[aria-labelledby=counts] li a[href='https://creativecommons.org/licenses/by/4.0/']", "CC BY 4.0"
    assert_select ".nd-glance", /Recordings.*None/m
    assert_select ".nd-glance", /through this site/ # the scripts go through this site (the facts card says so)
    assert_select ".nd-info__updated", /Last updated December 2026/ # the MCP server's line (#1058)
    assert_no_match(/set to discard IP addresses/, response.body)
  end

  test "every page's footer is one row of links: All companies, About, Our data, What's new, Add a company, Privacy, Contact (#700)" do
    [ root_path, companies_path, about_path ].each do |path|
      get path
      assert_select "footer.nd-footer nav[aria-label='About this site']" do
        assert_equal [ "All companies", "About", "Our data", "What's new", "Add a company", "Privacy", "Contact" ], css_select("footer.nd-footer a").map { |node| node.text.strip }
        assert_select "a[href='/companies']", "All companies"
        assert_select "a[href='/about']"
        assert_select "a[href='/data']"
        assert_select "a[href='/updates']"
        assert_select "a[href='/privacy']"
        link = css_select("a[rel=nofollow]").find { |node| node.text.strip == "Add a company" }
        assert link, "Add a company is a nofollow link"
        assert_equal new_correction_path(subject: "A missing company", page: path), link["href"]
        assert_select "a[href='mailto:hello@nuclear-directory.org']", "Contact"
      end
      assert_select "footer.nd-footer .nd-footer__desk, footer.nd-footer .nd-footer__count, footer.nd-footer .nd-footer__brand", 0
      assert_select "footer.nd-footer a[href='https://render.com']", 0
    end

    { about_path => "About", data_path => "Our data", privacy_path => "Privacy", disclaimer_path => "Disclaimer", bot_path => "NuclearDirectoryBot" }.each do |path, heading|
      get path
      assert_response :success
      assert_select "main", 1
      assert_select "h1", heading
      assert_select "meta[name=description]"
    end
  end

  test "the about page is in the sitemap and says it covers the US industry" do
    get sitemap_path
    assert_includes response.body, about_url
    get about_path
    assert_select "main", text: /US nuclear industry/
    assert_select "meta[name=description][content*='US nuclear industry']"
  end

  test "the data page describes the dataset and carries schema.org Dataset data for Dataset Search (#185)" do
    get data_path
    assert_response :success
    assert_select "link[rel=canonical][href=?]", data_url
    assert_select "main a[href='https://doi.org/10.5281/zenodo.23703377']", minimum: 1
    assert_select "main", text: /CC BY 4\.0/
    assert_select "main", text: /Companies: .*slug.*name/, minimum: 1

    ld = JSON.parse(css_select("script[type='application/ld+json']").first.text)
    assert_equal "Dataset", ld["@type"]
    assert_equal "https://doi.org/10.5281/zenodo.23703377", ld["identifier"]
    assert_equal "https://creativecommons.org/licenses/by/4.0/", ld["license"]
    assert_operator ld["description"].length, :>=, 50
    assert_equal StructuredDataHelper::PUBLISHED_TABLES.size * 2, ld["distribution"].size, "each table of v2026.11 (no release row yet) as CSV and JSON"
    assert_empty StructuredDataHelper::PUBLISHED_TABLES - Dataset::Export::TABLES.keys, "only tables the export knows, so the schema list has their columns"
    assert_select "main a[href*=?]", "deal_terms", count: 0
    assert_select "main a[href*=?]", "licensing_stages", count: 0
    assert ld["distribution"].all? { |file| file["contentUrl"].start_with?("https://raw.githubusercontent.com/tosinoladokun/nuclear-directory-data/v2026.11/") },
      "pinned to the release's tag, never main (Copilot, #952)"
    assert_select "main a[href=?]", "https://raw.githubusercontent.com/tosinoladokun/nuclear-directory-data/v2026.11/companies.csv"
    assert_select "main a[href^='https://raw.githubusercontent.com/'][href*='/main/']", count: 0

    assert_select "section[aria-labelledby=agents] h2", "Use with AI"
    assert_select "section[aria-labelledby=agents] .nd-codebox pre", "http://www.example.com/mcp"
    assert_select "section[aria-labelledby=agents] .nd-codebox button[data-action='copy#copy']", 2
    assert_select "section[aria-labelledby=agents] h3", "Claude"
    assert_select "section[aria-labelledby=agents] h3", "ChatGPT"
    assert_select "section[aria-labelledby=agents] h3", "Cursor"
    cursor = JSON.parse(css_select("section[aria-labelledby=agents] pre.nd-codebox__text--lines[tabindex='0']").first.text)
    assert_equal "http://www.example.com/mcp", cursor.dig("mcpServers", "nuclear-directory", "url"), "what he pastes into mcp.json"
    assert_select "section[aria-labelledby=agents] ul li", 3
    assert_select "section[aria-labelledby=agents] a[href='https://github.com/tosinoladokun/nuclear-directory/blob/main/docs/mcp.md']", "setup guide"

    get sitemap_path
    assert_includes response.body, data_url
    get about_path
    assert_select "a[href=?]", data_path
  end

  test "the data and about pages show the newest published release and only its tables (#950)" do
    get data_path
    assert_select "main", text: /v2026\.11/, minimum: 1
    assert_select "main", text: /Five tables/
    assert_select "main", text: /October 2026/
    assert_select "main a[href=?]", "https://github.com/tosinoladokun/nuclear-directory-data/blob/v2026.11/DATA-DICTIONARY.md"

    DatasetRelease.create!(version: "2026.12", status: "published", published_at: Time.zone.local(2026, 12, 2, 10), tables_included: Dataset::Export::TABLES.keys)
    DatasetRelease.create!(version: "2027.01", status: "draft", tables_included: Dataset::Export::TABLES.keys)
    get data_path
    assert_select "main", text: /v2026\.12/, minimum: 1
    assert_select "main", text: /Seven tables/
    assert_select "main", text: /December 2026/, minimum: 1, message: "Last updated follows the release (Design QA)"
    assert_select "main", text: /October 2026/, count: 0
    assert_select "main a[href=?]", "https://github.com/tosinoladokun/nuclear-directory-data/blob/v2026.12/DATA-DICTIONARY.md"
    assert_select "main a[href$=?]", "deal_terms.csv", count: 1
    assert_select "main a[href=?]", "https://raw.githubusercontent.com/tosinoladokun/nuclear-directory-data/v2026.12/deal_terms.csv"
    ld = JSON.parse(css_select("script[type='application/ld+json']").first.text)
    assert_equal 14, ld["distribution"].size
    assert ld["distribution"].all? { |file| file["contentUrl"].include?("/v2026.12/") }
    get about_path
    assert_select "main", text: /v2026\.12/, minimum: 1
    assert_select "main", text: /v2027\.01/, count: 0
  end

  test "the about page links to Google's preferred-source setting, with no Google script (#774)" do
    get about_path
    assert_select "a.nd-link[href='https://www.google.com/preferences/source?q=nuclear-directory.org']", text: "Add Nuclear Directory as a preferred source on Google"
    assert_select "script[src*='google.com']", 0
  end

  test "the about page's summary is one sentence: what the directory is (Tosin, 27 Nov)" do
    get about_path
    assert_select "p.nd-info__summary", text: "Nuclear Directory is a reference to the companies and facilities of the US nuclear industry."
  end

  test "the about page lists the public sources a fact needs, as a list (Tosin, 27 Nov)" do
    get about_path
    assert_select "section[aria-labelledby=built]" do
      assert_select "p", text: "We only publish a fact when we can point to a public source for it:"
      assert_equal [ "A regulator or agency record", "A regulatory filing", "The party's own announcement", "Named news or trade reporting" ],
        css_select("ul > li").map { |item| item.text.strip }
    end
    assert_no_match(/Directories and aggregators|power deal, investment or award needs/, response.body)
  end

  test "the about page has the licences and the dataset DOI" do
    get about_path
    assert_select "a[href='https://doi.org/10.5281/zenodo.23703377']", "doi:10.5281/zenodo.23703377"
    assert_select "main", text: /MIT/
    assert_select "main", text: /CC BY 4\.0/
  end

  test "the info pages are one About set: a menu, a plain summary, glance facts, short sections and a last-updated line (#660)" do
    { about_path => %w[what built data who contact], data_path => %w[what download schema agents licence cite],
      api_docs_path => %w[start companies plants categories answers limits licence],
      privacy_path => %w[collect counts agents cookie corrections errors hosting contact], bot_path => %w[identity behaviour blocking contact],
      disclaimer_path => %w[sources currency advice endorsement mistakes] }.each do |path, sections|
      get path
      assert_select "nav.nd-idx[aria-label='About this site'] a", 6
      assert_select "nav.nd-idx a[aria-current=page]", 1
      assert_select "h1.nd-info__title + p.nd-info__summary"
      assert_select "strong", text: "In short:", count: 0
      assert_select ".nd-glance dt", minimum: 3
      assert_equal sections, css_select("section h2").map { |h| h["id"] }, path
      assert_select ".nd-info__updated", path.in?([ about_path, privacy_path, api_docs_path ]) ? /Last updated December 2026/ : /Last updated October 2026/
    end

    get privacy_path
    assert_equal [ "What we collect", "Analytics", "AI agents and the API", "Cookies", "Corrections", "Error reports", "Hosting", "Questions" ], css_select("section h2").map(&:text)
    get disclaimer_path
    assert_equal %w[Sources Accuracy Advice Endorsement Corrections], css_select("section h2").map(&:text)
  end

  test "the about page: the facts, who runs it with a link to Tosin, and no profit line" do
    get about_path
    %w[Covers Sources Data\ licence Code\ licence Dataset].each { |label| assert_select ".nd-glance dt", text: /#{label}/ }
    assert_select ".nd-glance dt", text: "Price", count: 0
    assert_select ".nd-glance", text: /v2026\.11/
    assert_select "#who ~ p, #who + p", /builds and runs Nuclear Directory\. Hosting is supported by Render\./
    assert_select "a[href='https://tosinoladokun.com']", "Tosin Oladokun"
    assert_select "main", text: /not for profit|money only covers/i, count: 0
    assert_select "main", text: /A person checks each fact/, count: 0 # removed (Tosin, 27 Nov)
    assert_select "a.nd-chip[href='/disclaimer']", "Disclaimer" # still one tap away, in the About menu
  end

  test "text pages link the companies they name" do
    get privacy_path
    { "PostHog" => "https://posthog.com/privacy", "Sentry" => "https://sentry.io/privacy/",
      "Render" => "https://render.com/privacy", "IP Geolocation by DB-IP" => "https://db-ip.com" }.each do |name, url|
      assert_select "main a[href=?][rel=noopener]", url, text: name
    end
    assert_no_match(/utm_/, response.body)
  end

  test "the crawler page shows the user agent the crawler actually sends" do
    get bot_path

    assert_select "pre", DataQuality::Fetcher::USER_AGENT
    assert_select "pre", /User-agent: NuclearDirectoryBot\s+Disallow: \//
    assert_select ".nd-codebox button[data-action='copy#copy']", 2, "each code block has a Copy button"
    assert_equal [ "https://nuclear-directory.org/bot", DataQuality::Fetcher::CONTACT_EMAIL ],
      DataQuality::Fetcher::USER_AGENT[/\((.+)\)/, 1].delete_prefix("+").split("; ")
    assert_select "#contact + p a[href=?]", "mailto:#{DataQuality::Fetcher::CONTACT_EMAIL}"
  end

  test "the sitemap always lists Plants and sites, even with no public site yet" do
    get "/sitemap.xml"

    assert_includes response.body, "<loc>http://www.example.com/companies?category=plants</loc>"
  end

  test "company and plant pages carry lastmod: the latest change to them or anything their page shows" do
    company = organizations(:terrapower)
    company.verify!(by: "human:tosin") unless company.verified?
    company.update_columns(updated_at: Time.zone.parse("2026-01-02"))
    page = Source.create!(url: "https://example.com/lastmod", source_kind: "web_page", crawl_status: "ok")
    Evidence.create!(subject: company, source: page, quote: "q", found_by: "human")
    other = Organization.create!(name: "Lastmod Partner", verification_status: "verified", verified_by: "human:tosin")
    link = Relationship.create!(from_organization: company, to_organization: other, relationship_type: "supplies", verification_status: "verified", verified_by: "human:tosin")
    link.update_columns(updated_at: Time.zone.parse("2026-10-20"))
    Rails.cache.clear

    get "/sitemap.xml"
    xml = Nokogiri::XML(response.body).remove_namespaces!
    url = xml.xpath("//url").find { |node| node.at("loc").text.end_with?("/companies/#{company.slug}") }
    assert url, "the company is listed"
    assert_operator Date.parse(url.at("lastmod").text), :>=, Date.new(2026, 10, 20), "its link's change counts"

    # A pending link (not shown) changed later doesn't move it.
    shown = url.at("lastmod").text
    pending = Organization.create!(name: "Pending Partner", verification_status: "verified", verified_by: "human:tosin")
    Relationship.create!(from_organization: company, to_organization: pending, relationship_type: "funds", verification_status: "pending")
      .update_columns(updated_at: 1.day.from_now)
    Rails.cache.clear
    get "/sitemap.xml"
    again = Nokogiri::XML(response.body).remove_namespaces!.xpath("//url").find { |node| node.at("loc").text.end_with?("/companies/#{company.slug}") }
    assert_equal shown, again.at("lastmod").text
  end

  test "lastmod follows a partner's rename, a term on a link and a new citation" do
    company = organizations(:terrapower)
    company.verify!(by: "human:tosin") unless company.verified?
    page = Source.create!(url: "https://example.com/lastmod2", source_kind: "web_page", crawl_status: "ok")
    Evidence.create!(subject: company, source: page, quote: "q", found_by: "human")
    company.update_columns(updated_at: Time.zone.parse("2026-01-02"))
    partner = Organization.create!(name: "Renamed Partner", verification_status: "verified", verified_by: "human:tosin")
    link = Relationship.create!(from_organization: company, to_organization: partner, relationship_type: "supplies", verification_status: "verified", verified_by: "human:tosin")
    [ link, partner ].each { |row| row.update_columns(updated_at: Time.zone.parse("2026-01-02")) }
    Evidence.where(subject: company).update_all(created_at: Time.zone.parse("2026-01-02"))
    date = lambda do
      Rails.cache.clear
      get "/sitemap.xml"
      Nokogiri::XML(response.body).remove_namespaces!.xpath("//url").find { |n| n.at("loc").text.end_with?("/companies/#{company.slug}") }.at("lastmod").text
    end
    base = date.call
    partner.update_columns(updated_at: Time.zone.parse("2026-02-01"))
    assert_equal "2026-02-01", date.call, "a partner's change shows on the page"
    DealTerm.create!(link:, term_type: "offtake", capacity_mw: 5, verification_status: "verified", verified_by: "human:tosin").update_columns(updated_at: Time.zone.parse("2026-03-01"))
    assert_equal "2026-03-01", date.call, "a term on its link"
    Evidence.create!(subject: company, source: page, quote: "q2", found_by: "human").update_columns(created_at: Time.zone.parse("2026-04-01"))
    assert_equal "2026-04-01", date.call, "a new citation"
    assert_operator base, :<, "2026-02-01"
  end

  test "the sitemap lists public companies and plants, not hidden ones" do
    cite!(company("Kairos Power", roles: [ role("reactor_vendor") ]))
    cite!(company("CFS", techs: [ technology("fusion") ]))
    company("Hidden Co", verified: false)
    company("Unpublished Co").unpublish!(by: "human:test")
    plant("Plant Vogtle")
    plant("Hidden Site", verified: false)

    get "/sitemap.xml"

    assert_response :success
    assert_equal "application/xml", response.media_type
    assert_includes response.body, "<loc>http://www.example.com/companies/kairos-power</loc>"
    assert_includes response.body, "<loc>http://www.example.com/plants/plant-vogtle</loc>"
    assert_includes response.body, "<loc>http://www.example.com/companies?category=reactor-developers</loc>"
    assert_includes response.body, "<loc>http://www.example.com/companies?tag=fusion</loc>"
    assert_not_includes response.body, "category=components", "an empty bucket isn't listed"
    assert_not_includes response.body, "tag=uranium"
    assert_includes response.body, "<loc>http://www.example.com/companies?category=plants</loc>"
    assert_includes response.body, "<lastmod>", "company and plant pages carry one"
    assert_not_includes response.body, "hidden"
    assert_not_includes response.body, "unpublished-co"
  end

  test "robots.txt keeps crawlers out of admin, forms and search, and points to the sitemap" do
    get "/robots.txt"

    assert_response :success
    assert_equal "text/plain", response.media_type
    %w[/admin /corrections /search /design].each { |path| assert_includes response.body, "Disallow: #{path}\n" }
    assert_includes response.body, "Sitemap: http://www.example.com/sitemap.xml"
  end

  test "robots.txt names the search and AI crawlers as allowed, each with the same disallows (#185)" do
    get "/robots.txt"

    groups = response.body.split("\n\n").to_h { |group| [ group[/User-agent: (.+)/, 1], group ] }
    %w[GPTBot OAI-SearchBot ChatGPT-User ClaudeBot Claude-SearchBot Claude-User PerplexityBot Perplexity-User Google-Extended Applebot-Extended].each do |agent|
      assert_includes groups.fetch(agent), "Allow: /\n", agent
      %w[/admin /corrections /search /design].each { |path| assert_includes groups.fetch(agent), "Disallow: #{path}", "#{agent} keeps out of #{path}" }
    end
    assert_not_includes groups.fetch("*"), "Allow: /"
  end

  test "llms.txt is a plain-text guide: what it covers, how facts are sourced, main pages, citing, corrections" do
    cite!(company("Kairos Power", roles: [ role("reactor_vendor") ]))
    cite!(plant("Hermes 2", facility_type: "power_reactor", status: "under_construction"))
    get "/llms.txt"

    assert_response :success
    assert_equal "text/plain", response.media_type
    body = response.body
    assert_match(/\A# Nuclear Directory\n\n> A reference to the companies and facilities of the US nuclear industry/, body)
    assert_includes body, "- 1 companies:"
    assert_includes body, "- 1 plants and sites:"
    assert_includes body, "We don't publish a fact without a public source."
    assert_includes body, "[Reactor developers](http://www.example.com/companies?category=reactor-developers)"
    assert_includes body, "(http://www.example.com/sitemap.xml)"
    assert_includes body, "(http://www.example.com/updates.atom)"
    assert_includes body, DirectoryHelper::CORRECTIONS_EMAIL
    assert_not_includes body, "—"
  end

  test "AX: llms.txt names the dataset DOI, the feeds, the crawl rules and the dataset citation; every page links the feed, the guide and the dataset" do
    get "/llms.txt"
    assert_includes response.body, "https://doi.org/#{StructuredDataHelper::DATASET_DOI}"
    assert_includes response.body, updates_feed_url
    assert_includes response.body, robots_url
    assert_includes response.body, "[MCP server](http://www.example.com/mcp)"
    assert_includes response.body, "search_companies, get_company, list_facilities, get_facility, and get_summary."
    assert_match "For the data as a whole, cite the dataset", response.body

    get "/about"
    head = Nokogiri::HTML(response.body).at("head")
    assert_equal updates_feed_url, head.at("link[rel=alternate][type='application/atom+xml']")["href"]
    assert_equal llms_url, head.at("link[rel=alternate][type='text/plain']")["href"]
    assert_equal "https://doi.org/#{StructuredDataHelper::DATASET_DOI}", head.at("link[rel=describedby]")["href"]
  end

  test "the privacy page says what an AI agent's question records, and for how long (#1058)" do
    get privacy_path
    assert_select "section[aria-labelledby=agents] h2", "AI agents and the API"
    assert_select "section[aria-labelledby=agents] p", /which tool it used.*those words aren't recorded/
    assert_select "section[aria-labelledby=agents] p", /don't receive your conversation.*holds no IP address/
    assert_select "section[aria-labelledby=agents] p", /held in our server's memory to count requests over one minute/
    assert_select "section[aria-labelledby=agents] p", /PostHog for up to one year/
    assert_select "li", text: /MCP server/, count: 0
  end
end
