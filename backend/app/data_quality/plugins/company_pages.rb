# Enrich (#479): a company's own pages, read on request (the admin's Enrich
# button), against a fixed list of fields. Crawl reads each requested
# company's home page and up to PAGES more of its own about, company,
# technology, products and contact pages. Extract asks the extract model
# for what each page states, with one verbatim quote per value, under Data
# Quality's rules (#479): a value that isn't in its quote, or a quote that
# isn't on the page, is dropped, never guessed. Every finding is an
# ordinary claim on that page: matched, verified and approved by a person.
# Part 1: description, HQ, founded year, legal name, roles, technologies.
class DataQuality::Plugins::CompanyPages < DataQuality::Plugin
  PAGES = 4
  # A person's click on Enrich (#758): the deep look, more of its own pages,
  # news, partners, investors and projects first, and the stored sources that
  # name it read again for deals, partners, funding and plants.
  DEEP_PAGES = 12
  DEEP_LINK = /news|press|partners?|investors?|projects?|customers?|funding|announcements?/i
  DEEP_KINDS = %w[wire_press company_newsrooms trade_press usaspending_doe_awards arpa_e_projects nrc_adams doe_loans doe_programs].freeze
  DEEP_SOURCES = 50
  # Re-read stored sources a day, all clicks together (Infra): the rest wait for tomorrow.
  DEEP_SOURCES_PER_DAY = 100
  # Its own address for the same record: Form D (#504) saves that file's
  # filing rows under the plain URL, and Enrich keeps the raw JSON, so the
  # two never share one snapshot (the query is ignored by the SEC).
  EDGAR = "https://data.sec.gov/submissions/CIK%010d.json?enrich=1".freeze
  EDGAR_URL = %r{\Ahttps://data\.sec\.gov/submissions/CIK(\d{10})\.json\?enrich=1\z}
  # A company's record at USAspending.gov (#1030 part 3): the address it registered with the government (its SAM
  # registration), an official record for a missing headquarters. Looked up by exact name on a click.
  USASPENDING_SEARCH = "https://api.usaspending.gov/api/v2/recipient/".freeze
  USASPENDING_RECORD = "https://api.usaspending.gov/api/v2/recipient/%s/?enrich=1".freeze
  USASPENDING_URL = %r{\Ahttps://api\.usaspending\.gov/api/v2/recipient/([0-9a-f-]+-[A-Z])/\?enrich=1\z}i
  USASPENDING_ADDRESS = "Address: registered address (SAM registration)".freeze
  USASPENDING_FACTS = "This is a recipient's record at USAspending.gov, the U.S. government's federal spending site: the " \
    "recipient's name and the city, state and country of its registered address (its SAM registration). For a large firm " \
    "that address may be a branch rather than its headquarters.".freeze
  # EDGAR's exchange names, as the listing column has them.
  EDGAR_EXCHANGES = { "Nasdaq" => "NASDAQ", "NYSE" => "NYSE", "NYSE American" => "NYSE American", "OTC" => "OTC" }.freeze
  # US states: code => code, and name => code.
  STATES = %w[AL AK AZ AR CA CO CT DE FL GA HI ID IL IN IA KS KY LA ME MD MA MI MN MS MO MT NE NV NH NJ NM NY NC ND OH OK OR PA RI SC SD TN TX UT VT
    VA WA WV WI WY DC].to_h { |code| [ code, code ] }.freeze
  STATE_CODES = { "alabama" => "AL", "alaska" => "AK", "arizona" => "AZ", "arkansas" => "AR", "california" => "CA", "colorado" => "CO",
    "connecticut" => "CT", "delaware" => "DE", "florida" => "FL", "georgia" => "GA", "hawaii" => "HI", "idaho" => "ID", "illinois" => "IL",
    "indiana" => "IN", "iowa" => "IA", "kansas" => "KS", "kentucky" => "KY", "louisiana" => "LA", "maine" => "ME", "maryland" => "MD",
    "massachusetts" => "MA", "michigan" => "MI", "minnesota" => "MN", "mississippi" => "MS", "missouri" => "MO", "montana" => "MT",
    "nebraska" => "NE", "nevada" => "NV", "new hampshire" => "NH", "new jersey" => "NJ", "new mexico" => "NM", "new york" => "NY",
    "north carolina" => "NC", "north dakota" => "ND", "ohio" => "OH", "oklahoma" => "OK", "oregon" => "OR", "pennsylvania" => "PA",
    "rhode island" => "RI", "south carolina" => "SC", "south dakota" => "SD", "tennessee" => "TN", "texas" => "TX", "utah" => "UT",
    "vermont" => "VT", "virginia" => "VA", "washington" => "WA", "west virginia" => "WV", "wisconsin" => "WI", "wyoming" => "WY",
    "district of columbia" => "DC" }.freeze
  # The company's own pages worth reading, by their address or link text.
  LINK = /about|company|who-we-are|mission|technolog|products?|solutions|reactor|contact|overview|investors?|partners?|projects?/i
  PROMPT_VERSION = "company_pages-7".freeze
  EXCHANGES = %w[NASDAQ NYSE NYSE\ American TSX TSXV LSE ASX OTC].freeze
  # Part 2 (#479): links in the directory's own verbs.
  COMPANY_VERBS = %w[supplies invests_in funds offtake_with subsidiary_of].freeze
  PLANT_VERBS = %w[owns operates vendor_for].freeze
  # A link is what is so now, never a plan.
  PLANNED = /\b(plans? to|planning to|aims? to|will|intends? to|in talks|exploring|considering)\b/i
  # A round the company says it has, not one it seeks.
  RAISED = /\b(raised|raises|closed|closes|secured|secures|completed)\b/i
  # The form of agreement, from the quote's own words (#439's list); the
  # first that matches, early stages first so an "MOU for a PPA" stays an MOU.
  AGREEMENT_WORDS = {
    "mou" => /\b(memorandum of understanding|MOU)\b/i, "loi" => /\b(letter of intent|LOI)\b/i,
    # Loose words only next to what makes them an agreement ("regulatory
    # framework", a trade tariff or "another option" aren't deals).
    "framework" => /\bframework (agreement|contract)\b/i, "option" => /\boption (agreement|contract|to (buy|purchase))\b/i,
    "preorder" => /\bpre-?order\b/i,
    "development_agreement" => /\bdevelopment agreement\b/i, "prepayment" => /\bprepay(ment)?\b/i,
    "ppa" => /\b(power purchase agreement|PPA)\b/i, "supply_agreement" => /\bsupply (agreement|contract)\b/i,
    "tariff_subscription" => /\btariff (subscription|agreement|contract)\b/i
  }.freeze
  # A round, not a grant, award, loan or contract; an exact figure only.
  ROUND_WORDS = /\b(round|funding|financing|series\s+[a-z]\b|seed|investment|(raised|raise|raises)\s+(equity|capital))/i
  NOT_A_ROUND = /\b(awards?|grants?|contracts?|loans?|debt|credit\s+facility|PPA|power\s+purchase)\b/i
  INEXACT = /\b(up\s+to|more\s+than|over|about|around|roughly|approximately|approx\.?|nearly|almost|some|close\s+to|in\s+excess\s+of|upwards\s+of|at\s+least|total|totals|totaling|totalling)\b|~/i
  # An MOU, letter of intent, framework, option, term sheet or non-binding agreement.
  PROVISIONAL = /\b(memorandum of understanding|MOU|letter of intent|LOI|framework|option|term sheet|non-binding)\b/i
  # An owner's quote says it owns.
  OWNERSHIP = /\b(own|owns|owned|owner|ownership|stake|share)\b|\d+(\.\d+)?\s?%/i
  FIELDS = %w[description hq_city hq_state founded_year legal_name].freeze

  INSTRUCTIONS = <<~TEXT.freeze
    You read one page of a company's own website and report only what the page itself states about that company, for a nuclear
    industry directory. Fill a field only when the page states it plainly; otherwise leave it null or empty.
    Every value needs a quote: a sentence or phrase copied exactly from the page, and the value must appear in that quote.
    Fields:
    - description: one neutral sentence of what the company as a whole is or does, copied from the page (no adjectives like leading or
      world-class; leave it null if the page only has marketing language, a mission or vision statement, or describes one division,
      subsidiary or product line rather than the company).
    - hq_city and hq_state: where its headquarters are. Only from (a) an address the page labels headquarters, head office, main office,
      corporate office, "our office" or "our address", or (b) the only street address on the page, next to the company's own name.
      Never when the page lists several offices, plants or sites without marking one as the main one, and never another or parent
      company's address. The quote is the full address line with the company's name and the city, state and ZIP as written.
    - founded_year: only if the quote contains the year it was founded.
    - legal_name: only an exact legal name with its suffix (Inc., LLC, Corp.), as written.
    - roles: what the company does, from the role keys given; never from "plans to", "aims to" or "will".
    - technologies: what it works on, from the technology keys given.
    For roles and technologies the quote itself must state the activity in a sentence: a menu heading, a navigation label or a list
    of links is not enough.
    If the page is about another company (a partner, parent, customer, or a press item about someone else), report nothing.
    - listing: a public company's stock listing (exchange and ticker, e.g. NASDAQ and OKLO), only as the page states it.
    - links: another company or a plant this company has a stated relationship with. The quote must name both this company (or
      "we") and the other party, and state the relationship in a sentence. Verbs: supplies, invests_in, funds, offtake_with
      (the buyer offtakes power from the seller: company_first is true when this company buys, false when it sells), subsidiary_of (only when the page says it is a subsidiary or wholly owned), and for
      plants owns, operates, vendor_for (it designed the plant's reactor). company_first is true when this company does the verb to
      the other ("we supply X"), false when the other does it to this company ("X invested in us"). No amounts or dates here.
      Never a link from "plans to", "aims to", "will", "intends to", "in talks" or "exploring": only what is so now.
      An MOU, framework, letter of intent, option, term sheet or non-binding agreement is never a signed deal: report it only when
      the quote itself says which it is, so that word stays with it.
      owns needs an ownership statement ("owns", "owned by", a stake or share); hosting a site or campus is not owning the plant.
    - rounds: this company's own funding rounds the page says it raised or closed (not one it plans or seeks). amount: the amount
      exactly as the quote writes it ("$37 million"), or null; round: its name as written ("Series B", "seed"), or null; date: the
      date exactly as the quote writes it ("December 6, 2024"), or null. The quote must name this company (or "we") and the round.
      Not grants, awards, loans, debt or contracts; not a round of another company; amounts exactly as written, never summed.
      Never investors' names, valuations or totals across rounds.
    - deals: an agreement this company has with another company to buy or sell power, or to supply fuel, equipment or services.
      other: the other company as named; role: "buyer" when this company buys, "seller" when it sells or supplies; goods: "power"
      for electricity or capacity, "supply" for fuel, equipment or services; amount and capacity exactly as the
      quote writes them ("$80 million", "500 MW"), or null; date as written, or null. The quote must name both parties (or "we"),
      say what kind of agreement it is (power purchase agreement, supply agreement, MOU, letter of intent, framework, option…),
      and state it as signed or in force, never planned.
    Never report people (founders, executives, staff), investors or customers from logo lists, plant status or capacity, numbers
    you computed, or anything about another company. A subsidiary's work isn't its parent's.
  TEXT

  # Gap fill (Tosin, 29 Oct): each night Enrich is also asked for the
  # GAP_FILL_PER_NIGHT published companies with the most empty basics; what
  # their pages say goes through the usual claims, checks and approval.
  # 15 a night (DQ, 2 Nov: claims shrinking, settled in one daily pass); 20 if under ~30 claims a night.
  GAP_FILL_PER_NIGHT = 15
  # New pending companies get their own nightly budget on top (PM, 10 Nov).
  NEW_PER_NIGHT = 15

  def initialize(fetcher: DataQuality::Fetcher.new, llm: nil, directory: DataQuality::DirectoryClient.new, gap_fill: GAP_FILL_PER_NIGHT,
    site_finder: nil)
    @fetcher, @llm, @directory, @gap_fill = fetcher, llm, directory, gap_fill
    @site_finder = site_finder || DataQuality::Plugins::LeadFinder.new(fetcher:, directory:)
  end

  # A click that still lacks a field searches the web for it (#1030): at most this many searches, each field once a week
  # (the finder's own rest), within the finder's separate daily limit for clicks.
  FIELD_SEARCHES_PER_CLICK = 5
  FIELD_QUERIES = { "description" => "%s nuclear company", "hq_city" => "%s headquarters" }.freeze
  # Never fetched from a search: social and directory pages, and the leads-only sources (DATA.md): they name a company
  # but never state its facts for the directory.
  SEARCH_SKIP = /(?:\A|\.)(?:linkedin|facebook|twitter|x|youtube|instagram|crunchbase|bloomberg|wikipedia|github|medium|smrintel|gem|globalenergymonitor|world-nuclear|ans|gain\.inl)\.[a-z.]+\z|buyers-?guide/i
  # What a page found by a search may say about a company: its basics only. Deals, investments, awards, links to other
  # companies or plants, listings and licensing stay with the company's own pages and official records (DATA.md).
  BASIC_FIELDS = %w[description hq_city hq_state founded_year].freeze

  # Companies a night whose site a click asked to be found (each search is a paid call, capped by the finder's own daily limit too).
  SITE_CLICKS = 5

  def crawl(_run)
    stats = { "companies" => 0, "pages" => 0 }
    # A website read for one company tonight is not read again for another (#534, #1084):
    # the later request waits for tomorrow, once the first one's findings are extracted.
    read_for = {}
    sites = {}
    # Once a day, whatever starts the run (a manual Enrich runs this too):
    # the night's quota is kept in its crawl run's stats.
    if @gap_fill.positive? && !gap_filled_today?
      # Pending companies with no website first get one looked for (DQ, 19 Nov).
      sites = @site_finder.find_sites
      stats["sites_looked_for"] = sites.size if sites.any?
      # A site found is read the same night for that company (description,
      # HQ, category), before anyone approves it as its website (PM, 19 Nov:
      # leads to Creates run alone); DQ checks every claim as usual.
      sites.each do |id, found|
        next unless found.outcome == :proposed && found.website
        next if read_for.key?(site_key(found.website)) && read_for[site_key(found.website)] != id

        read_for[site_key(found.website)] = id
        read_site(id, found.website, stats)
        stats["sites_read"] = stats.fetch("sites_read", 0) + 1
      end
      gap = @directory.request_gap_fill(limit: @gap_fill, new_limit: NEW_PER_NIGHT)
      stats["gap_fill"] = gap[:requested]
      stats["gaps_without_website"] = gap[:without_website] if gap[:without_website].any?
    end
    # A click on a company with no website (#1084): its site is looked for now, as at night, and read in this run
    # the way any click is (deep). A site found is proposed as its website claim for the owner to approve, with the page as its source.
    @directory.enrich_site_queue(limit: SITE_CLICKS).each do |id, name, requested_at, deep|
      # Already searched tonight by the nightly pass: its outcome is reused, not a second search.
      found = sites[id] || @site_finder.find_site(id, name)
      # Today's search limit or a busy search: it stays waiting, and the next run asks again.
      next stats["site_retries"] = stats.fetch("site_retries", 0) + 1 if found.outcome == :retry

      if found.outcome == :proposed && found.website
        # Another company's request holds this site tonight: this one waits for tomorrow.
        if read_for.key?(site_key(found.website)) && read_for[site_key(found.website)] != id
          stats["deferred_shared_website"] = stats.fetch("deferred_shared_website", 0) + 1
          next
        end
        read_for[site_key(found.website)] = id
        read_company(id, found.website, nil, deep, stats, search: false, read_for:)
        stats["sites_read"] = stats.fetch("sites_read", 0) + 1
      end
      # No site confirmed: a click still searches the web for what it lacks.
      next if !(found.outcome == :proposed && found.website) && deep && search_fields(id, stats, read_for:) == :defer

      stats["site_clicks"] = stats.fetch("site_clicks", 0) + 1
      @directory.mark_enriched(id, requested_at)
      stats["companies"] += 1
    end
    @directory.enrich_queue(limit: @gap_fill + NEW_PER_NIGHT + 5).each do |id, _name, website, requested_at, sec_cik, deep|
      # A website another queued company shares was read for it tonight: this
      # request waits for tomorrow, once that one's findings are extracted (#534).
      if (home_url = website.to_s.strip.presence) && read_for.key?(site_key(home_url)) && read_for[site_key(home_url)] != id
        stats["deferred_shared_website"] = stats.fetch("deferred_shared_website", 0) + 1
        next
      end
      read_for[site_key(home_url)] = id if home_url
      # Its searched site couldn't be asked (Brave busy or capped), or a site it names is held by another request tonight:
      # the request stays waiting for the next run.
      next if read_company(id, website, sec_cik, deep, stats, read_for:).in?(%i[retry defer])

      @directory.mark_enriched(id, requested_at)
      stats["companies"] += 1
    end
    stats
  end

  # One company's request: its SEC record, its home page and own pages, and on a click the deeper read.
  def thin_home?(home) = home.nil? || !home.crawl_ok? || home.content_text.blank? || body_text(home).length < THIN_PAGE

  def read_company(id, website, sec_cik, deep, stats, search: true, read_for: {})
    before = stats["pages"]
    home = nil
    # Part 3: a public company's SEC record (EDGAR), the primary source for
    # its legal name, listing and headquarters address (Data Quality).
    if sec_cik.present? && (edgar = page(format(EDGAR, sec_cik.to_i)))
      DataQuality::Snapshot.take(edgar, fetcher: @fetcher)
      # Read before this version of its claims (website, 2 Nov): extracted again.
      edgar.update!(extracted_sha256: nil) if edgar.extracted_sha256.present? && edgar.extracted_rows_sha256 != rows_sha256(edgar)
      stats["pages"] += 1
    end
    # A home page that couldn't be read is answered as read (the Enrich page
    # shows why, from the page's own status), and a new request reads again.
    # A malformed website (EDGAR-only companies may have one) is skipped, never stops the run.
    if @directory.readable_website?(website) && (home = page(website, for_id: id))
      DataQuality::Snapshot.take(home, fetcher: @fetcher)
      read_again_if_new_version(home)
      stats["pages"] += 1
      links = own_links(home, deep:)
      # A home page that links little (a JavaScript menu): its sitemap names the About and Company pages (#802).
      links = (links + sitemap_links(home)).uniq if links.size < 2
      # A click on a one-page site with no links and no sitemap (#758): the usual About and Contact addresses are tried.
      links = (links + guessed_links(home)).uniq if deep && links.size < 2
      links.first(deep ? DEEP_PAGES : PAGES).each do |url|
        own = page(url, for_id: id) or next
        DataQuality::Snapshot.take(own, fetcher: @fetcher)
        read_again_if_new_version(own)
        stats["pages"] += 1
      end
    end
    # How many pages were read for this company, for Data Quality's report.
    (stats["by_company"] ||= {})[id] = stats["pages"] - before
    return unless deep

    # A click on a company that still lacks a field (#758): its own pages are read again for it, even
    # unchanged ones, since an earlier read may have left it out (a model miss, a rule since changed).
    gaps = @directory.profile_gaps(id).any?
    stats["gap_rereads"] = stats.fetch("gap_rereads", 0) + reread_own_pages(id) if gaps
    # Still short of a field and its own site says little (a one-page parent's site, a site that won't load, #758 parts 3 and 4):
    # the other sites it names for itself are read, else its website is searched for (the nightly search's own daily limit).
    if gaps && thin_home?(home) && (waiting = follow_other_sites(id, home, stats, search:, read_for:))
      return waiting
    end

    # An official record first (#1030 part 3): its registered address at USAspending.gov, for a missing headquarters.
    covered = gaps ? official_records(id, stats) : []
    # (not held back with the site search: that is for the nightly pass's own search, this has its own limit)
    waiting = search_fields(id, stats, read_for:, skip: covered) if gaps
    return waiting if waiting

    stats["deep"] = stats.fetch("deep", 0) + 1
    room = deep_room(stats)
    stats["deep_sources"] = stats.fetch("deep_sources", 0) + reread_sources_naming(id, limit: [ room, DEEP_SOURCES ].min)
  end

  # An SEC record with what extract proposes from it: a new version reads it again.
  EDGAR_VERSION = "edgar-website-1"
  # A thin page (#802) read before its page data counted: a new version reads it again (Copilot).
  THIN_VERSION = "thin-pages-1"
  def rows_sha256(source)
    if source.url.match?(EDGAR_URL)
      return Digest::SHA256.hexdigest("#{EDGAR_VERSION}\n#{source.content_text}") if source.content_text.present?

      return
    end
    return super unless source.content_text.present? && body_text(source).length < THIN_PAGE

    Digest::SHA256.hexdigest("#{THIN_VERSION}\n#{source.content_text}")
  end

  def extract(source, run)
    return edgar_claims(source) if source.url.match?(EDGAR_URL)
    return usaspending_claims(source) if source.url.match?(USASPENDING_URL)
    # A sitemap is only read for its links, never for claims.
    return [] if source.url.match?(%r{/sitemap\.xml\z})

    # The company the page was read for (#534), else the domain's owner.
    company = (@directory.organization(id: source.enrich_organization_id) if source.enrich_organization_id) ||
      @directory.organization(domain: source.domain)
    return [] unless company
    text = visible_text(source)
    # A page with no text at all (an image link only) has no model call, but its link can still name the company's other site.
    claims = text.blank? ? [] : model_claims(company, source, text, run)
    website_claim = other_site_claim(company, source)
    claims << website_claim if website_claim
    claims = basics_only(claims) if found_page?(company, source)
    # A quote found only in the page's data (a thin JavaScript page, #802) says so, for DQ's review.
    body = body_text(source) if claims.any?
    claims.each { |claim| claim[:notes] = PAGE_DATA_NOTE if claim[:quote].present? && !body.include?(claim[:quote].squish) }
    claims
  end

  # A link quote (a thin page naming the company's other site) is the href attribute as written on the page: it
  # isn't visible text, so it is checked against the stored page itself, and the verifier is shown the markup around it.
  LINK_QUOTE = /\Ahref\s*=/i

  def quote_in_source?(source, quote)
    if source.url.match?(USASPENDING_URL)
      lines = source.content_text.to_s.lines(chomp: true)
      return quote.to_s.lines(chomp: true).then { |wanted| wanted.any? && (wanted - lines).empty? }
    end
    return source.content_text.to_s.include?(quote.to_s) if quote.to_s.match?(LINK_QUOTE)

    super
  end

  def source_facts(source) = source.url.match?(USASPENDING_URL) ? USASPENDING_FACTS : super

  def verification_context(source, quote)
    return super unless quote.to_s.match?(LINK_QUOTE)

    html = source.content_text.to_s
    html[[ (html.index(quote.to_s) || 0) - 300, 0 ].max, 900 + quote.to_s.length]
  end

  # A claim a person rejected isn't proposed again by a later read of the same page (a re-read after a click, DQ and PM, #758):
  # its field stays blank on purpose. Open claims and decisions on other claims are handled as before.
  def earlier_claims(source)
    source.candidates.where(kind: "organization", status: "rejected").where("candidates.review_origin IS DISTINCT FROM 'dropped'")
  end

  def waiting_claim(attrs, earlier_claims)
    earlier_claims.find { |claim| claim.kind == attrs[:kind].to_s && claim.payload.to_h == attrs[:payload].to_h }
  end

  # What the model reads off the page, kept to what its quotes show.
  def model_claims(company, source, text, run)
    run&.update!(prompt_version: PROMPT_VERSION)
    found = llm.structured(role: :extract, schema:, schema_name: "company_pages", crawl_run: run, reasoning_effort: "low",
      messages: [ { role: "system", content: INSTRUCTIONS }, { role: "user", content: prompt(company.name, text) } ]).data
    # A new company gets any role; a published one only its own published roles, as sightings, so a re-read
    # never looks like a dropped role (Copilot) and never proposes a new one.
    roles = company.verification_status == "pending" ? nil : @directory.role_keys(company.id)
    claims = candidates(company.name, found, text, url: source.url, roles:)
    # One description per company per read (DQ, 31 Oct): only from the page
    # that says what the company is (its About page, else its home page).
    claims.reject! { |claim| claim[:kind] == "organization" && claim[:payload].key?("description") } unless found_page?(company, source) || description_page?(source, company)
    claims
  end

  # Only a company's basics, from a page found by a search (#1030): its description, headquarters, founding year, roles and technologies.
  def basics_only(claims)
    claims.select do |claim|
      case claim[:kind]
      when "organization" then (claim[:payload].keys - [ "name" ]).all? { |key| BASIC_FIELDS.include?(key) }
      when "organization_role", "organization_technology" then true
      else false
      end
    end
  end

  PAGE_DATA_NOTE = "Quote from page data (meta, structured or embedded data), not the page's visible text".freeze

  private
    # The company's one description page, the same on every read and retry:
    # among its readable pages (read for it, or on its domain and read for no
    # one), an About-like page wins, then the home page, then the oldest.
    ABOUT_PAGE = %r{/(?:about(?:-us)?|who-we-are|our-company|company)(?:\.html?)?/?\z}i
    def description_page?(source, company)
      chosen = description_page_id(company.id, source.domain)
      chosen.nil? || chosen == source.id
    end

    # The id of the page that states what the company is (nil when it has one readable page or none).
    def description_page_id(company_id, domain)
      pages = Source.crawl_ok.where(source_kind:).where.not(content_text: [ nil, "" ])
      # A company with no domain has no unattributed pages on it: blank would match every page that has none.
      pages = pages.where(enrich_organization_id: company_id).or(pages.where(enrich_organization_id: nil, domain:)) if domain.present?
      pages = pages.where(enrich_organization_id: company_id) if domain.blank?
      # One page at a time (memory): its address, and whether it can't state what the company is.
      pages = pages.select(:id, :url, :title, :content_text, :crawl_status).find_each(batch_size: 1).map { |page| [ page.id, page.url, error_page?(page) || thin_home?(page) ] }
      return if pages.size <= 1

      # An error page served as if it were there (#758), or a thin shell (a JavaScript menu, a landing page), can't
      # state what the company is: a page that can, such as a followed site's home page, wins over it.
      readable = pages.reject(&:last)
      pages = readable if readable.any?
      pages = pages.map { |id, url, _| [ id, url ] }
      path = ->(url) { URI(url).path.to_s rescue "" }
      (pages.find { |_, url| path.(url).match?(ABOUT_PAGE) } || pages.find { |_, url| path.(url).delete("/").empty? } || pages.min_by(&:first)).first
    end

    NOT_FOUND = /\b(?:page|404|file|resource)\b.{0,30}\bnot\s+found\b|\bnot\s+found\b.{0,30}\b404\b|\b404\b.{0,20}\b(?:error|not\s+found)\b|\berror\s*404\b/i
    # A short page that says it isn't there: a missing address answered with 200.
    def error_page?(source)
      text = body_text(source)
      title = source.title.to_s.presence || source.content_text.to_s.first(5_000)[%r{<title[^>]*>(.*?)</title>}mi, 1].to_s
      text.length < 1_500 && (text.match?(NOT_FOUND) || title.match?(NOT_FOUND))
    end

    def gap_filled_today?
      CrawlRun.where(stage: "crawl", source_kind:, started_at: Time.current.all_day).where("stats ? 'gap_fill'").exists?
    end

    def llm = @llm ||= DataQuality::OpenRouter::Client.new

    # The company's registered address at USAspending.gov, when it is on a click's way (#1030 part 3): looked up by
    # exact name (one search, free), its record stored as a page read for the company, and claimed as a headquarters
    # for the owner's yes or no. Returns the fields it covers, so the web search isn't asked for them too.
    def official_records(id, stats)
      return [] if @directory.organization_hq_city(id)

      company = @directory.organization(id:) or return []
      recipient = usaspending_recipient(company.name, stats) or return []
      source = page(format(USASPENDING_RECORD, recipient), for_id: id) or return []
      source.update!(title: "USAspending.gov recipient record (registered address, SAM registration)") if source.title.blank?
      outcome = DataQuality::Snapshot.take(source, fetcher: @fetcher) { |body| usaspending_lines(body) }
      stats["usaspending_#{outcome}"] = stats.fetch("usaspending_#{outcome}", 0) + 1 unless %i[changed unchanged skipped_recent].include?(outcome)
      stats["pages"] += 1
      usaspending_address(source) ? [ "hq_city" ] : []
    rescue *DataQuality::Fetcher::NETWORK_ERRORS
      stats["usaspending_failed"] = stats.fetch("usaspending_failed", 0) + 1
      []
    end

    # The id of the recipient whose name is the company's, exactly (case, punctuation and Inc./LLC aside), or nil.
    def usaspending_recipient(name, stats)
      response = @fetcher.post_json(USASPENDING_SEARCH, { keyword: name, limit: 10, page: 1, sort: "amount", order: "desc" })
      unless response.kind == :ok
        stats["usaspending_#{response.kind}"] = stats.fetch("usaspending_#{response.kind}", 0) + 1
        return
      end
      wanted = @directory.normalize_organization_name(name)
      rows = Array(JSON.parse(response.body)["results"]) rescue (return)
      row = rows.find { |result| result["id"].to_s.match?(/\A[0-9a-f-]+-[A-Z]\z/i) && @directory.normalize_organization_name(result["name"].to_s) == wanted }
      stats["usaspending_not_found"] = stats.fetch("usaspending_not_found", 0) + 1 unless row
      row && row["id"]
    end

    def usaspending_lines(body)
      json = JSON.parse(body)
      location = json["location"] || {}
      [ "Recipient: #{json['name'].to_s.squish}", "Parent: #{json['parent_name'].to_s.squish}", USASPENDING_ADDRESS, "City: #{location['city_name'].to_s.squish}",
        "State: #{location['state_code']}", "Country: #{location['country_code']}" ].join("\n")
    end

    # The stored record's address when it is a US city and state of the recipient itself (not a parent's branch).
    def usaspending_address(source)
      lines = source.content_text.to_s.lines(chomp: true)
      facts = lines.to_h { |line| line.split(": ", 2) }
      return unless facts["Country"] == "USA" && facts["City"].present? && STATES.key?(facts["State"].to_s) && facts["Recipient"].present?
      return if facts["Parent"].present? && !facts["Parent"].squish.casecmp?(facts["Recipient"].squish)

      facts
    end

    def usaspending_claims(source)
      company = @directory.organization(id: source.enrich_organization_id) if source.enrich_organization_id
      return [] unless company && !@directory.organization_hq_city(company.id)
      return [] unless @directory.normalize_organization_name(usaspending_address(source)&.fetch("Recipient").to_s) == @directory.normalize_organization_name(company.name)

      facts = usaspending_address(source)
      quote = source.content_text.lines(chomp: true).select { |line| line.start_with?("Recipient: ", "Address: ", "City: ", "State: ") }.join("\n")
      [ { kind: "organization", quote:, payload: { "name" => company.name, "hq_city" => facts["City"].titleize, "hq_state" => facts["State"] },
        notes: "From the company's registered address at USAspending.gov (its SAM registration); for a large firm it may be a branch, not the headquarters." } ]
    end

    # What a company's EDGAR record states, read as data (no model): its
    # single listing and its business address's city and
    # state. Each quote is the exact fragment of the stored record.
    def edgar_claims(source)
      cik = source.url[EDGAR_URL, 1]
      company = @directory.organization(sec_cik: cik) or return []
      text = source.content_text.to_s
      data = JSON.parse(text) rescue (return [])
      fragment = ->(pattern) { text[pattern] }
      claims = []
      # EDGAR's name is upper case and sometimes shortened, so it's never a
      # legal name (Data Quality). Several tickers (share classes) are skipped.
      tickers, exchanges = Array(data["tickers"]), Array(data["exchanges"])
      ticker, exchange = tickers.first, EDGAR_EXCHANGES[exchanges.first]
      if tickers.size == 1 && exchanges.size == 1 && ticker && exchange && (quote = fragment.(/"tickers":\s*\[[^\]]*\],\s*"exchanges":\s*\[[^\]]*\]/))
        claims << { kind: "organization", payload: { "name" => company.name, "exchange" => exchange, "ticker" => ticker }, quote: }
      end
      business = data.dig("addresses", "business") || {}
      city, state = business["city"].to_s.strip, business["stateOrCountry"].to_s.strip
      street = "#{business['street1']} #{business['street2']}"
      # Only a US state (EDGAR codes other places A1, X1…), never a PO box.
      if city.present? && STATES.key?(state) && !street.match?(/\b(P\.?\s*O\.?\s*Box|Post\s+Office\s+Box)\b/i) && (quote = fragment.(/"business":\s*\{[^}]*\}/))
        claims << { kind: "organization", payload: { "name" => company.name, "hq_city" => city.titleize, "hq_state" => state }, quote: }
      end
      # The website the company gave the SEC, only when it has none on file (gap fill, 2 Nov).
      website = data["website"].to_s.strip
      if website.match?(%r{\A(?:https?://)?[a-z0-9.-]+\.[a-z]{2,}(?:/\S*)?\z}i) && !@directory.organization_website(company.id) && (quote = fragment.(/"website":\s*"[^"]*"/))
        # Its home page over https (DQ, 2 Nov: our sites' policy; never a deep path).
        host = (URI.parse(website.match?(%r{\Ahttps?://}i) ? website : "https://#{website}").host rescue nil)
        claims << { kind: "organization", payload: { "name" => company.name, "website" => "https://#{host}" }, quote: } if host
      end
      claims
    end

    # A page of this kind, made or taken over from a page cited by hand.
    # for_id: the company the page is being read for (#534); a website two
    # companies share is theirs in turn, the latest request's while it's read.
    def page(url, for_id: nil)
      url = url.to_s.strip
      return unless url.match?(%r{\Ahttps?://}i)

      source = Source.find_or_create_by!(url:) { |new_page| new_page.source_kind = source_kind }
      source.update!(source_kind:) if source.source_kind == "web_page"
      # Read for another company now: extracted again, in this one's name.
      if for_id && source.enrich_organization_id != for_id
        source.update!(enrich_organization_id: for_id, extracted_sha256: nil, extracted_rows_sha256: nil)
      end
      source
    end

    # Sources earlier runs re-queued today (their crawl stats).
    def deep_sources_today
      CrawlRun.where(source_kind:, stage: "crawl", started_at: Time.current.all_day).where("stats ? 'deep_sources'")
        .sum(Arel.sql("(stats->>'deep_sources')::int"))
    end

    # Stored sources of the kinds that hold deals, partners, funding and
    # plants which name the company: their next extraction reads them again
    # (each in its own plug-in's way, with its own checks). Returns how many.
    # A company's own site pages (read for it, or on its domain and read for no one), marked to be extracted again.
    def reread_own_pages(id)
      domain = @directory.organization(id:)&.domain.presence
      pages = Source.where(source_kind:, enrich_organization_id: id)
      pages = pages.or(Source.where(source_kind:, enrich_organization_id: nil, domain: [ domain, "www.#{domain}" ])) if domain
      pages = pages.where.not("sources.url LIKE ?", "https://data.sec.gov/%")
      # The 13-page budget counts pages already waiting for their read (a click's new pages), so no more go to the model.
      room = DEEP_PAGES + 1 - pages.where(extracted_sha256: nil).where.not(content_text: [ nil, "" ]).count
      return 0 if room <= 0

      done = pages.where.not(extracted_sha256: nil)
      # The page that states what the company is comes first when it lacks a description: it alone may fill it.
      first = description_page_id(id, domain) if @directory.profile_gaps(id).include?("description")
      ids = (done.where(id: first).ids + done.where.not(id: first).order(fetched_at: :desc).ids).first(room)
      # Both hashes, so Extract's unchanged-rows shortcut can't skip it.
      Source.where(id: ids).update_all(extracted_sha256: nil, extracted_rows_sha256: nil)
      ids.size
    end

    def reread_sources_naming(id, limit: DEEP_SOURCES)
      names = @directory.organization_names(id)
      # Short all-capital aliases (TVA) count too, in capitals only, as the wire reads them (Copilot).
      long = names.select { |name| name.length >= 4 }
      short = names.select { |name| name.match?(/\A[A-Z0-9&]{2,3}\z/) }
      return 0 if (long.empty? && short.empty?) || limit <= 0

      # Each name as a whole phrase (a POSIX regular expression, its special characters escaped).
      phrase = ->(list) { "(^|[^[:alnum:]])(#{list.map { |name| name.gsub(/[.*+?^${}()|\[\]\\]/) { |char| "\\#{char}" } }.join('|')})($|[^[:alnum:]])" }
      matching = Source.none
      matching = matching.or(Source.where("content_text ~* ?", phrase.(long))) if long.any?
      matching = matching.or(Source.where("content_text ~ ?", phrase.(short))) if short.any?
      ids = Source.where(source_kind: DEEP_KINDS).where.not(extracted_sha256: nil).merge(matching)
        .order(fetched_at: :desc).limit(limit).ids
      # Both hashes, so Extract's unchanged-rows shortcut can't skip it (Copilot).
      Source.where(id: ids).update_all(extracted_sha256: nil, extracted_rows_sha256: nil)
      ids.size
    end

    # Other sites the company's thin home page links to, whose name carries its own (moltexenergyltd.com names moltexenergy.com):
    # [[home page address, the link's href attribute exactly as written on the page]]. Never a social, news or
    # reference site, and at most OTHER_SITES.
    OTHER_SITES = 2
    HREF = /<a\b[^>]*?\s(href\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>"']+)))/i
    def other_site_links(name, home)
      return [] unless home&.crawl_ok? && home.content_text.present?

      token = name.to_s.downcase.gsub(/[^a-z0-9 ]/, " ").split.first.to_s
      return [] if token.length < 4

      base = home.final_url.presence || home.url
      own = registrable(URI(base).host)
      home.content_text.scan(HREF).filter_map do |raw, double, single, bare|
        uri = (URI.join(base, CGI.unescapeHTML(double || single || bare)) rescue next)
        host = uri.host.to_s.downcase
        next unless uri.scheme == "https" && host.present? && registrable(host) != own && !host.match?(DataQuality::Plugins::LeadFinder::NOT_OWN)
        next unless registrable(host).split(".").first.include?(token)

        [ "https://#{host}/", raw ]
      end.uniq(&:first).first(OTHER_SITES)
    end

    # The company's saved home page, thin, names another site carrying its name: that site is proposed as its website
    # (the owner decides; never applied on its own), the link as written on the page being the quote.
    def other_site_claim(company, source)
      saved = @directory.organization_website(company.id).to_s
      return unless saved.present? && thin_home?(source) && source.crawl_ok?

      uri = (URI(source.url) rescue nil)
      return unless uri && [ "", "/" ].include?(uri.path.to_s) && uri.host.to_s.downcase.delete_prefix("www.") == (URI(saved).host.to_s.downcase.delete_prefix("www.") rescue nil)

      url, quote = other_site_links(company.name, source).first
      { kind: "organization", payload: { "name" => company.name, "website" => url.chomp("/") }, quote: } if url
    end

    # A host's registrable domain: its last two labels, three under a country's second level (co.uk).
    def registrable(host)
      labels = host.to_s.downcase.delete_prefix("www.").split(".")
      keep = labels.size > 2 && labels[-1].length == 2 && %w[co com gov ac org net edu].include?(labels[-2]) ? 3 : 2
      labels.last(keep).join(".")
    end

    # Returns :retry when the search couldn't be asked, :defer when a site its page names is held by another request
    # tonight (#534): either way the request stays waiting for the next run. A searched site another request holds is
    # only proposed as its website (its search is done and rests a week); it is read once approved.
    def follow_other_sites(id, home, stats, search:, read_for:)
      name = @directory.organization(id:)&.name
      return if name.blank?

      held = lambda do |url|
        next false unless read_for.key?(site_key(url)) && read_for[site_key(url)] != id

        stats["deferred_shared_website"] = stats.fetch("deferred_shared_website", 0) + 1
        true
      end
      links = other_site_links(name, home)
      deferred = false
      links.each do |url, _|
        next deferred = true if held.(url)

        read_for[site_key(url)] = id
        read_site(id, url, stats)
        stats["other_sites"] = stats.fetch("other_sites", 0) + 1
      end
      return :defer if deferred
      # A search once a week at most for a company (the finder's own rest), and never when its page named another site.
      return if links.any? || !search || @site_finder.searched_recently?(id)

      found = @site_finder.find_site(id, name)
      if found.outcome == :retry
        stats["site_retries"] = stats.fetch("site_retries", 0) + 1
        return :retry
      end
      return unless found.outcome == :proposed && found.website && !held.(found.website)

      read_for[site_key(found.website)] = id
      read_site(id, found.website, stats)
      stats["sites_searched"] = stats.fetch("sites_searched", 0) + 1
      nil
    end

    # The key a site is held under: as Source stores its address, so a home page with or without its slash is one.
    def site_key(url) = Source.bare_homepage(url.to_s.strip)

    SITEMAP_BYTES = 512.kilobytes
    GUESSED_PATHS = %w[/about /about-us /contact /contact-us /company].freeze

    # The usual About and Contact addresses on the home page's own site, for a site that links to none of them.
    # A page that isn't there is stored as unreadable and read as nothing (robots.txt and spacing apply as to any page).
    def guessed_links(home)
      return [] unless home.crawl_ok?

      uri = URI(home.final_url.presence || home.url)
      return [] unless uri.scheme == "https" && uri.host.present?

      GUESSED_PATHS.map { |path| URI.join("https://#{uri.host}", path).to_s }
    rescue URI::Error
      []
    end

    # The site's sitemap.xml (read like any page: robots, spacing, once a day),
    # its own pages worth reading, About and Company first. At most 4.
    def sitemap_links(home)
      base = home.final_url.presence || home.url
      host = URI(base).host.to_s.downcase.delete_prefix("www.")
      sitemap = page(URI.join(base, "/sitemap.xml").to_s) or return []
      # A small sitemap only, and only the addresses kept (Infra: memory and a 1 GB database).
      DataQuality::Snapshot.take(sitemap, fetcher: @fetcher, max_bytes: SITEMAP_BYTES)
      sitemap.reload
      return [] unless sitemap.crawl_ok? && sitemap.content_text.present?

      urls = if sitemap.content_text.lstrip.start_with?("<")
        found = Nokogiri::XML(sitemap.content_text).remove_namespaces!.css("url > loc").map { |loc| loc.text.strip }
          .select { |url| (uri = (URI(url) rescue nil)) && uri.scheme == "https" && uri.host.to_s.downcase.delete_prefix("www.") == host && uri.path.match?(LINK) }
        sitemap.update_columns(content_text: found.first(50).join("\n"))
        found
      else
        sitemap.content_text.lines.map(&:strip)
      end
      urls.sort_by { |url| URI(url).path.match?(/about|company|who-we-are/i) ? 0 : 1 }.first(4)
    rescue URI::Error, Nokogiri::XML::SyntaxError
      []
    end

    # A click on a company that still lacks a field: the web is searched for each missing one, and the top results are
    # read as pages for the company. Best effort: a search that can't be asked (the day's limit, Brave) never holds the
    # click. Returns :defer when a result is held by another request tonight (#534): it waits, and its search's results are
    # kept for the retry.
    def search_fields(id, stats, read_for: {}, skip: [])
      name = @directory.organization(id:)&.name or return
      done = 0
      (@directory.profile_gaps(id) - skip).each do |field|
        template = FIELD_QUERIES[field] or next
        break if done >= FIELD_SEARCHES_PER_CLICK

        status, urls = @site_finder.search_field(id, field, format(template, "\"#{name}\""))
        if %i[capped failed].include?(status)
          stats["field_search_#{status}"] = stats.fetch("field_search_#{status}", 0) + 1
          break
        end
        done += 1
        stats["field_searches"] = stats.fetch("field_searches", 0) + 1 if status == :ok
        urls.reject { |url| (URI(url).host.to_s.downcase rescue "").match?(SEARCH_SKIP) }.each do |url|
          key = site_key(url)
          if read_for.key?(key) && read_for[key] != id
            stats["deferred_shared_website"] = stats.fetch("deferred_shared_website", 0) + 1
            return :defer
          end
          # The shared daily budget of deep reads (#758): found pages are charged to it, and stop when it is spent.
          if deep_room(stats) <= 0
            stats["search_pages_over_budget"] = stats.fetch("search_pages_over_budget", 0) + 1
            next
          end
          # A page another plugin already holds (a wire release, a newsroom item) is read by that one, never taken over.
          kept = Source.find_by(url: key)
          next if kept && !%w[web_page company_pages].include?(kept.source_kind)

          read_for[key] = id
          found = page(url, for_id: id) or next
          DataQuality::Snapshot.take(found, fetcher: @fetcher)
          stats["pages"] += 1
          stats["search_pages"] = stats.fetch("search_pages", 0) + 1
          stats["deep_sources"] = stats.fetch("deep_sources", 0) + 1
        end
      end
      nil
    end

    def deep_room(stats) = DEEP_SOURCES_PER_DAY - deep_sources_today - stats.fetch("deep_sources", 0)

    # A page the web search found for the company that isn't on its own domain: only basics are taken from it.
    def found_page?(company, source)
      return false if company.domain.present? && registrable(source.domain) == registrable(company.domain)

      CrawlRun.where(source_kind: "lead_finder", stage: "crawl").where("stats @> ?", { "urls" => [ source.url ] }.to_json).exists?
    end

    # A page extracted under an older version of what's read from it is extracted again.
    def read_again_if_new_version(source)
      source.reload
      # Only thin pages have a new version; any other page is never sent to the model again for this.
      return unless source.extracted_sha256.present? && source.content_text.present? && body_text(source).length < THIN_PAGE
      return if source.extracted_rows_sha256 == rows_sha256(source)

      source.update!(extracted_sha256: nil, extracted_rows_sha256: nil)
    end

    # A company's home page and up to PAGES of its own pages, read for it.
    def read_site(id, website, stats)
      home = page(website, for_id: id) or return
      DataQuality::Snapshot.take(home, fetcher: @fetcher)
      stats["pages"] += 1
      links = own_links(home)
      links = (links + sitemap_links(home)).uniq if links.size < 2
      links.first(PAGES).each do |url|
        own = page(url, for_id: id) or next
        DataQuality::Snapshot.take(own, fetcher: @fetcher)
        stats["pages"] += 1
      end
    end

    # Links on the home page to the company's own pages worth reading.
    def own_links(home, deep: false)
      return [] unless home.crawl_ok? && home.content_text.present?

      # Relative links are read against where the page ended (#525).
      base = home.final_url.presence || home.url
      host = URI(base).host.to_s.downcase.delete_prefix("www.")
      found = Nokogiri::HTML(home.content_text).css("a[href]").filter_map do |link|
        url = URI.join(base, link["href"]).to_s.split("#").first rescue next
        uri = URI(url)
        said = "#{uri.path} #{link.text}"
        next unless uri.host.to_s.downcase.delete_prefix("www.") == host && uri.scheme == "https" && ![ home.url, base ].include?(url) &&
          said.match?(deep ? Regexp.union(LINK, DEEP_LINK) : LINK)

        [ url, said.match?(DEEP_LINK) ]
      end
      # A deep read takes news, partners, investors… first, by address or link text (Copilot).
      found = found.sort_by.with_index { |(_, first), index| [ first ? 0 : 1, index ] } if deep
      found.map(&:first).uniq
    end

    def prompt(name, text)
      choices = @directory.company_fact_choices
      "Company: #{name}\nRole keys: #{choices['role'].map(&:first).join(', ')}\n" \
        "Technology keys: #{choices['technology'].map(&:first).join(', ')}\n\nPage text:\n#{text.first(12_000)}"
    end

    HQ_LABEL = /\b(?:headquarter(?:s|ed)|head office|main office|corporate office|our office|our address)\b/i
    # "1 MAIN ST, AUSTIN, TX 78701": its street number and ZIP.
    STREET_ADDRESS = /\b(\d{1,6})\s+[A-Z0-9 .'#-]{2,60}?,\s*[A-Z .'-]{2,40},?\s+[A-Z]{2}\s+(\d{5})\b/
    # A US street address's "ST 12345" (or ZIP+4).
    US_ADDRESS = /\b[A-Z]{2}\s+\d{5}(?:-\d{4})?\b/

    # A labelled headquarters line, or an address line when the page has exactly one address.
    def hq_quote_allowed?(quote, page_text)
      return true if quote.to_s.match?(HQ_LABEL)

      return false unless quote.to_s.match?(US_ADDRESS)

      # Distinct addresses by street number and ZIP, so two offices in one ZIP count as two;
      # the same address repeated (header and footer) counts once.
      page = page_text.upcase
      streets = page.scan(STREET_ADDRESS).uniq
      streets.any? ? streets.size == 1 : page.scan(US_ADDRESS).uniq.size == 1
    end

    # Only what's in its quote, with a quote on the page; keys from the lists.
    def candidates(name, found, text, url: nil, roles: [])
      page = text.downcase.squish
      quoted = ->(value, quote) { quote.present? && page.include?(quote.downcase.squish) && (value.nil? || quote.downcase.include?(value.to_s.downcase)) }
      choices = @directory.company_fact_choices.transform_values { |pairs| pairs.map(&:first) }
      fields = FIELDS.filter_map do |field|
        value, quote = found.dig(field, "value"), found.dig(field, "quote")
        # Every value inside its own quote, a description included (Data Quality).
        next if value.blank? || !quoted.(value, quote)

        # An HQ only as Data Quality rules it (10 Nov): a labelled main address,
        # or the page's one street address; never one of several unmarked.
        next if %w[hq_city hq_state].include?(field) && !hq_quote_allowed?(quote, page)

        value = value.to_s.strip
        # The directory keeps a state as its two-letter code ("Texas" in the quote is TX).
        value = (STATES[value.upcase] || STATE_CODES[value.downcase] or next) if field == "hq_state"
        { kind: "organization", payload: { "name" => name, field => value }, quote: quote.strip }
      end
      listing = found["listing"]
      if listing && EXCHANGES.include?(listing["exchange"]) && listing["ticker"].to_s.match?(/\A[A-Z0-9][A-Z0-9.\-]{0,7}\z/) &&
          quoted.(listing["ticker"], listing["quote"]) && listing["quote"].to_s.downcase.include?(listing["exchange"].to_s.downcase)
        fields << { kind: "organization", payload: { "name" => name, "exchange" => listing["exchange"], "ticker" => listing["ticker"] },
          quote: listing["quote"].strip }
      end
      Array(found["links"]).each do |link|
        other, verb, quote = link["other"].to_s.strip, link["verb"], link["quote"]
        next if other.blank? || !quoted.(other, quote)
        # The quote names both parties (this company, or "we"), states what is
        # so now, and an owner's quote says it owns (Data Quality's rules).
        next unless quote.downcase.include?(name.downcase) || quote.match?(/\b(we|our|us)\b/i)
        next if quote.match?(PLANNED)
        next if verb == "owns" && !quote.match?(OWNERSHIP)
        # A provisional agreement can't keep its stage on a plain link
        # (DATA.md section 2): it comes through as a deal term instead (#524).
        next if quote.match?(PROVISIONAL)

        if link["other_is"] == "plant"
          next unless PLANT_VERBS.include?(verb)

          fields << { kind: "facility_relationship", quote: quote.strip,
            payload: { "organization" => { "name" => name }, "facility" => { "name" => other }, "relationship_type" => verb } }
        else
          next unless COMPANY_VERBS.include?(verb)

          ends = [ { "name" => name }, { "name" => other } ]
          ends.reverse! unless link["company_first"]
          fields << { kind: "relationship", quote: quote.strip,
            payload: { "from_organization" => ends.first, "to_organization" => ends.last, "relationship_type" => verb } }
        end
      end
      Array(found["deals"]).each do |item|
        deal = two_party_deal(name, item, quoted, url) and fields << deal
      end
      Array(found["rounds"]).each do |item|
        round = funding_round(name, item, quoted, url) and fields << round
      end
      # Categories (roles) are Data Quality's, by hand (28 Oct), except for a
      # new company not yet approved: proposed for Data Quality to read (PM, 10 Nov).
      # roles: nil for a new company (any role); else only these keys, already published.
      { "roles" => [ "organization_role", "role" ], "technologies" => [ "organization_technology", "technology" ] }.each do |list, (kind, key)|
        Array(found[list]).each do |item|
          next unless choices.fetch(key).include?(item["key"]) && quoted.(nil, item["quote"])
          next if list == "roles" && roles && !roles.include?(item["key"])

          fields << { kind:, payload: { "organization" => { "name" => name }, key => item["key"] }, quote: item["quote"].strip }
        end
      end
      fields
    end

    # A round the company states it raised, as a deal term (#401's kind) on
    # the company itself: "announced", since only one party states it (Data
    # Quality's two-party rule). Every value is in the quote; the ID keeps a
    # re-read of the page on the same row.
    def funding_round(name, item, quoted, url)
      quote = item["quote"].to_s.strip
      amount_text, round, date_text = item.values_at("amount", "round", "date").map { |value| value.to_s.strip.presence }
      return unless quoted.(nil, quote) && (quote.downcase.include?(name.downcase) || quote.match?(/\b(we|our|us)\b/i))
      return if quote.match?(PLANNED) || !quote.match?(RAISED) || !quote.match?(ROUND_WORDS) || quote.match?(NOT_A_ROUND) || quote.match?(INEXACT)
      return if [ amount_text, round, date_text ].compact.any? { |value| !quote.downcase.include?(value.downcase) }

      amount = dollars(amount_text) if amount_text
      return if amount_text && !(amount && whole_dollars?(amount_text, quote))
      return unless amount || round

      # A page's date is when it was announced; it's the round's date only when
      # the quote says the round closed on it (Data Quality).
      # "On <date>, <a few words> closed": the date is the closing's, never an
      # announcement's ("On March 1 we announced that we had closed…").
      # Either order: "On <date>, X closed…" or "X closed … on <date>".
      date = Regexp.escape(date_text.to_s)
      between = quote[/\bon\s+#{date},?\s+((?:\S+\s+){0,4}?)(?:closed|completed)\b/i, 1] ||
        quote[/\b(?:closed|completed)\b((?:\s+\S+){0,8}?)\s+on\s+#{date}\b/i, 1] if date_text
      on_close = between && !between.match?(/announc|said|report/i)
      starts_on = (Date.parse(date_text) if on_close && date_text.match?(/\b(19|20)\d\d\b/)) rescue nil
      { kind: "deal_term", quote:, payload: {
        "organization" => { "name" => name }, "link_type" => "Organization", "term_type" => "funding_round", "status" => "announced",
        # The amount as a number, so "$37 million" and "$37M" are the same round;
        # its closing date, or with neither a name nor a date its quote, tells
        # two rounds of one amount apart.
        "external_id" => "page:#{url}##{[ round&.downcase&.squish, amount&.to_s('F'), starts_on&.iso8601,
          (round_digest(quote, amount_text, amount) unless round || starts_on) ].compact.join(' ')}", "amount_usd" => amount&.to_s("F"), "round" => round,
        "starts_on" => starts_on&.iso8601 }.compact }
    end

    # A deal between this company and another (#256), as a deal term on
    # their link: "announced", since only this company states it (Data
    # Quality's two-party rule). The form of agreement is read from the
    # quote's own words; every value is in the quote.
    def two_party_deal(name, item, quoted, url)
      other, quote = item["other"].to_s.strip, item["quote"].to_s.strip
      return if other.blank? || !quoted.(other, quote)
      return unless quote.downcase.include?(name.downcase) || quote.match?(/\b(we|our|us)\b/i)
      return if quote.match?(PLANNED) || quote.match?(INEXACT)

      agreement = AGREEMENT_WORDS.find { |_key, words| quote.match?(words) }&.first or return
      amount_text, capacity_text, date_text = item.values_at("amount", "capacity", "date").map { |value| value.to_s.strip.presence }
      return if [ amount_text, capacity_text, date_text ].compact.any? { |value| !quote.downcase.include?(value.downcase) }

      amount = dollars(amount_text) if amount_text
      capacity = megawatts(capacity_text) if capacity_text
      return if (amount_text && !(amount && whole_dollars?(amount_text, quote))) || (capacity_text && !(capacity && whole_number?(capacity_text, quote)))

      # The date is the signing's only when the quote ties them: "signed … on
      # <date>" or "On <date>, X signed", never an announcement's date.
      date = Regexp.escape(date_text.to_s)
      between = quote[/\bon\s+#{date},?\s+((?:\S+\s+){0,4}?)sign(?:ed|s)\b/i, 1] ||
        quote[/\bsign(?:ed|s)\b((?:\s+\S+){0,14}?)\s+on\s+#{date}\b/i, 1] if date_text
      signed_on = (Date.parse(date_text) if between && !between.match?(/announc|said|report/i) && date_text.match?(/\b(19|20)\d\d\b/)) rescue nil
      return unless %w[buyer seller].include?(item["role"]) && %w[power supply].include?(item["goods"])

      # The link's verb from what's traded; its direction from who buys (Data
      # Quality): offtake_with runs buyer to seller, supplies supplier to buyer.
      buyer, seller = item["role"] == "buyer" ? [ name, other ] : [ other, name ]
      verb = item["goods"] == "power" ? "offtake_with" : "supplies"
      from, to = verb == "offtake_with" ? [ buyer, seller ] : [ seller, buyer ]
      { kind: "deal_term", quote:, payload: {
        "link_type" => "Relationship", "from_organization" => { "name" => from }, "to_organization" => { "name" => to }, "relationship_type" => verb,
        "term_type" => "offtake", "agreement" => agreement, "status" => "announced",
        # Values, not their wording, so "500 MW" and "0.5 GW" are the same deal.
        # Its signing date when known, else the quote with its values as
        # numbers, tells two same-size deals with one company apart.
        "external_id" => "page:#{url}##{[ other.downcase.squish, agreement, amount&.to_s('F'), capacity && "#{capacity.to_s('F')} mw",
          signed_on&.iso8601 || deal_digest(quote, { amount_text => amount, capacity_text => capacity && "#{capacity.to_s('F')} mw" }) ].compact.join(' ')}",
        "amount_usd" => amount&.to_s("F"), "capacity_mw" => capacity&.to_s("F"), "signed_on" => signed_on&.iso8601 }.compact }
    end

    # "500 MW", "1.2 GW" as megawatts; nil otherwise.
    def megawatts(text)
      match = text.match(/\A([\d,]+(?:\.\d+)?)\s*(MW|GW|megawatts?|gigawatts?)\z/i) or return
      number = BigDecimal(match[1].delete(","))
      match[2].downcase.start_with?("g") ? number * 1000 : number
    end

    # A short digest of an unnamed, undated round's quote, with its amount
    # written as its value, so "$5 million" and "$5M" read again are the same round.
    def round_digest(quote, amount_text, amount)
      text = quote.downcase.squish
      text = text.sub(amount_text.downcase, amount.to_s("F")) if amount_text && amount
      Digest::SHA256.hexdigest(text)[0, 10]
    end

    # A short digest of a deal's quote with its values written as numbers, so
    # rewording "500 MW" as "0.5 GW" keeps the same ID.
    def deal_digest(quote, values)
      text = quote.downcase.squish
      values.each { |written, value| text = text.sub(written.downcase, value.is_a?(BigDecimal) ? value.to_s("F") : value.to_s) if written && value }
      Digest::SHA256.hexdigest(text)[0, 10]
    end

    # A number stands whole in its quote: "500 MW" isn't the end of "1,500 MW".
    def whole_number?(text, quote)
      at = quote.downcase.index(text.downcase) or return false
      !quote[0...at].match?(/[\d.,]\z/)
    end

    # The amount stands whole in its quote, in US dollars: "$37" isn't
    # "$37 million", and "C$37 million" or "$37 million CAD" aren't dollars.
    def whole_dollars?(amount_text, quote)
      at = quote.downcase.index(amount_text.downcase) or return false
      before, after = quote[0...at], quote[(at + amount_text.length)..].to_s
      # A digit, or a point or comma before one, continues the number; a full stop or comma after it doesn't.
      return false if after.match?(/\A\d|\A[.,]\d|\A\s*(million|billion|thousand|m|bn|b|k)\b/i)
      return false if before.match?(/[A-Za-z]\z/) || after.match?(/\A\s*(CAD|AUD|NZD|HKD|SGD|EUR|GBP|JPY|CHF|CNY|RMB|KRW|INR|C\$|A\$)\b/i)

      true
    end

    # "$37 million", "$1.2 billion", "$37,000,000" as dollars; nil otherwise.
    def dollars(text)
      match = text.match(/\A(?:US)?\$\s?([\d,]+(?:\.\d+)?)\s*(million|billion|m|bn|b)?\z/i) or return
      number = BigDecimal(match[1].delete(","))
      number * { "million" => 1e6, "m" => 1e6, "billion" => 1e9, "bn" => 1e9, "b" => 1e9 }.fetch(match[2].to_s.downcase, 1).to_i
    end

    def schema
      quoted = { type: %w[object null], additionalProperties: false, required: %w[value quote],
        properties: { value: { type: "string" }, quote: { type: "string" } } }
      keyed = { type: "array", items: { type: "object", additionalProperties: false, required: %w[key quote],
        properties: { key: { type: "string" }, quote: { type: "string" } } } }
      listing = { type: %w[object null], additionalProperties: false, required: %w[exchange ticker quote],
        properties: { exchange: { type: "string" }, ticker: { type: "string" }, quote: { type: "string" } } }
      links = { type: "array", items: { type: "object", additionalProperties: false, required: %w[other other_is verb company_first quote],
        properties: { other: { type: "string" }, other_is: { type: "string", enum: %w[company plant] },
          verb: { type: "string", enum: COMPANY_VERBS + PLANT_VERBS }, company_first: { type: "boolean" }, quote: { type: "string" } } } }
      maybe = { type: %w[string null] }
      deals = { type: "array", items: { type: "object", additionalProperties: false,
        required: %w[other role goods amount capacity date quote],
        properties: { other: { type: "string" }, role: { type: "string", enum: %w[buyer seller] },
          goods: { type: "string", enum: %w[power supply] }, amount: maybe, capacity: maybe, date: maybe,
          quote: { type: "string" } } } }
      rounds = { type: "array", items: { type: "object", additionalProperties: false, required: %w[amount round date quote],
        properties: { amount: maybe, round: maybe, date: maybe, quote: { type: "string" } } } }
      { type: "object", additionalProperties: false, required: [ *FIELDS, "roles", "technologies", "listing", "links", "rounds", "deals" ],
        properties: FIELDS.index_with { quoted }.merge("roles" => keyed, "technologies" => keyed, "listing" => listing, "links" => links,
          "rounds" => rounds, "deals" => deals) }
    end
end
