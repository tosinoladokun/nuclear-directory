# The lead finder (one lead pipeline, Tosin 10 Nov; #752): turns a company
# lead from any source (Tosin's "Suggest a company", newsletters, trade
# press…) into a new-company claim, or says why it can't.
#
#   LeadFinder.call(lead_id) # => Outcome
#
# 1. Find the website, first-party only: a website given; a news link's
#    "About <Company>" paragraph link; SEC's ticker list (an exact name) and
#    the company's EDGAR record; then the web search API (Brave, at most
#    SEARCHES_PER_DAY a day, its results only candidates to check). A
#    LinkedIn link gives the name only: LinkedIn is never fetched.
# 2. Verify on the site's own home page (robots and blocks as everywhere):
#    it names the company, states nuclear work, and is in the US.
# 3. Dedupe by name, alias and domain against the directory.
# 4. Propose: the home page is stored as this kind's source (its title is the
#    company's name) and Extract + Match make the pending company, with its
#    website; Enrich reads it the same night (#751) for description, HQ and
#    category, and Data Quality checks it before Tosin's Create.
class DataQuality::Plugins::LeadFinder < DataQuality::Plugin
  Outcome = Data.define(:outcome, :candidate_id, :organization_id, :name, :website, :reason, :found)

  SEARCH_API = "https://api.search.brave.com/res/v1/web/search".freeze
  # Paid, no attribution credit (PM, 10 Nov).
  # Raised for the pending-company backlog (Tosin, 19 Nov): ~$8-10 a month at $5 per 1,000.
  SEARCHES_PER_DAY = 60
  USAGE = "brave_searches".freeze
  # A day Brave said its limit is reached: no more searches that day.
  STOPPED = "brave_stopped".freeze
  # Leads found a day, whatever asks (Infra, 10 Nov: a pasted long list can't spend the quotas).
  # Leads (Backend gates them at 50) plus the nightly pending-company sites (SITES_PER_NIGHT).
  FINDS_PER_DAY = 100
  FINDS = "finds".freeze
  # Extra same-site pages read for a lead, a day (Infra: a big batch can't spike the crawl): about eight for each of
  # the night's leads that need them. A lead that meets the limit waits for tomorrow.
  NUCLEAR_PAGES = "nuclear_pages".freeze
  PAGES_CAPPED = "Today's limit of extra pages is reached; tried again tomorrow".freeze
  NUCLEAR_PAGES_PER_DAY = 120
  LEAD_MARK = "#lead-finder".freeze
  # A company's own wire release that gave the nuclear-work quote (#1021), copied as this kind's source: the release's
  # address, this mark, then the host of the company's own site, which the claim's website is.
  RELEASE_MARK = "#lead-finder-release=".freeze
  # Brave's plan allows 1 request a second (Infra): this much between our calls.
  SEARCH_GAP = 1.1
  # Another run holding this kind's lock: waits and tries again, then :retry (not a try).
  BUSY_TRIES = 3
  BUSY_WAIT = 30
  SEARCH_RESULTS = 5
  # Asked for in one request (the same price), so dropping our own pages still leaves enough.
  SEARCH_FETCH = 20
  NUCLEAR = DataQuality::Plugins::WirePress::STRONG_NUCLEAR
  # Is it a US company (DATA.md, "Is it a US company?"; #987): "United States", "U.S." (also before a space), a US ZIP,
  # "Charlotte, NC", "Idaho Falls, Idaho", or a headquarters in a US region ("will remain in the Bay Area").
  US_POSTAL = "A[LKZR]|C[AOT]|D[EC]|FL|GA|HI|I[ADLN]|K[SY]|LA|M[ADEINOST]|N[CDEHJMVY]|O[HKR]|PA|RI|S[CD]|T[NX]|UT|V[AT]|W[AIVY]".freeze
  US_STATES = %w[Alabama Alaska Arizona Arkansas California Colorado Connecticut Delaware Florida Georgia Hawaii Idaho Illinois
    Indiana Iowa Kansas Kentucky Louisiana Maine Maryland Massachusetts Michigan Minnesota Mississippi Missouri Montana Nebraska
    Nevada Ohio Oklahoma Oregon Pennsylvania Tennessee Texas Utah Vermont Virginia Washington Wisconsin Wyoming] +
    [ "New Hampshire", "New Jersey", "New Mexico", "New York", "North Carolina", "North Dakota", "Rhode Island", "South Carolina",
      "South Dakota", "West Virginia" ]
  US_CITY = "[A-Z][a-z]+(?:[ .'-]+[A-Z][a-z]+){0,3}".freeze
  US = /(?<![[:alnum:]])(?:United States|U\.S\.(?:A\.?)?|USA)(?![[:alnum:]])|\b(?:#{US_POSTAL})\s+\d{5}\b|\b#{US_CITY},\s+(?:#{US_POSTAL})\b|\b#{US_CITY},\s+(?:#{US_STATES.join('|')})\b/
  US_HQ_REGION = /headquarter\w*\b[^.]{0,80}?\b(?:the (?:San Francisco )?Bay Area|Silicon Valley|Washington,? D\.?C\.?)/i
  # A US listing counts only with US incorporation beside it: foreign companies list on Nasdaq too (DQ, 27 Nov).
  US_LISTING = /\b(?:Nasdaq|NYSE(?: American)?)\s*:\s*[A-Z]{1,5}\b/
  US_INCORPORATION = /\bInc\.?\s*[·|,–-]\s*Delaware\b|\ba Delaware (?:corporation|limited liability company|LLC)\b|\bincorporated in (?:the State of )?Delaware\b/i
  NEWS_HOSTS = /(?:\A|\.)(?:prnewswire|businesswire|globenewswire|accessnewswire|world-nuclear-news|ans|nucnet|neimagazine|utilitydive|reuters|bloomberg|yahoo)\.(?:com|org)\z/
  NOT_OWN = /(?:\A|\.)(?:linkedin|twitter|x|facebook|youtube|instagram|wikipedia|crunchbase|bloomberg|google|sec|prnewswire|cision|nuclear-directory)\.[a-z.]+\z/

  @@last_search = nil

  def self.call(lead_id, finder: new, input: nil) = finder.find(lead_id, input:)

  # Brave searches made in a month (each is a recorded crawl run), for PM's cost report:
  #   DataQuality::Plugins::LeadFinder.searches_in(Date.new(2026, 11))
  # As times, to the month's last second: a Date range ends at 00:00 on its last day.
  # Both kinds are paid calls: the nightly finder's and the Enrich click's (#1030), each with its own daily limit.
  def self.searches_in(month) = CrawlRun.where(source_kind: "lead_finder", stage: "crawl")
    .where("stats ? '#{USAGE}' OR stats ? '#{ENRICH_USAGE}'").where(started_at: month.in_time_zone.all_month).count

  # The same month, apart by where each came from.
  def self.searches_by_source(month)
    runs = CrawlRun.where(source_kind: "lead_finder", stage: "crawl").where(started_at: month.in_time_zone.all_month)
    { "nightly" => runs.where("stats ? '#{USAGE}'").count, "click" => runs.where("stats ? '#{ENRICH_USAGE}'").count }
  end

  def initialize(fetcher: DataQuality::Fetcher.new, directory: DataQuality::DirectoryClient.new, search: nil,
    search_key: ENV["BRAVE_SEARCH_API_KEY"], sleeper: ->(seconds) { sleep seconds }, pipeline: ->(plugin) { DataQuality::Pipeline.run("lead_finder", plugin:, only: %w[extract match]) })
    @fetcher, @directory, @search, @search_key, @pipeline, @sleeper = fetcher, directory, search, search_key, pipeline, sleeper
  end

  # Nothing to crawl on a schedule: each lead is found when asked.
  def crawl(_run) = {}

  # input: what Tosin typed (#752), read in place of the lead's name.
  # Leads a person put in (Tosin's Add a lead or list, DQ's Leads.md): their
  # company may be foreign with US nuclear operations (Cameco, Framatome,
  # Orano; PM, 11 Nov), so its home page needn't show a US address.
  PERSON_KEYS = /\A(?:admin:|list:|leads-md:)/
  # Leads from an industry list (GAIN's, NEA's): a big engineering firm's home page rarely says nuclear, so its other
  # pages are read too (28 Dec 2026: Burns & McDonnell, Parsons). They must still show they're a US company.
  LIST_KEYS = /\A(?:gain|nea)-/

  # Pending companies created from a name alone (NRC, DOE, ARPA-E) have no
  # website, so Enrich can't read them for a category (DQ, 19 Nov: 50 of 50).
  # Each night up to SITES_PER_NIGHT of them get the same search and check as
  # a lead (named, nuclear, US), each at most once a week; a site that checks
  # out is proposed as their website claim (matched to them by name). The
  # finds and searches count toward the same daily limits.
  SITES_PER_NIGHT = 50
  SITE_FOR = "site_for".freeze

  # Whether a completed search for this company's site was made in the last week (its rest).
  def searched_recently?(id) = tried_sites.include?(id)

  def tried_sites
    CrawlRun.where(source_kind:, stage: "crawl", started_at: 7.days.ago..).where("stats ? '#{SITE_FOR}'")
      .pluck(Arel.sql("(stats->>'#{SITE_FOR}')::bigint")).to_set
  end

  # Searches for one missing field of a company, on an Enrich click (#1030): its own daily limit, apart from the nightly
  # finder's, so a day of clicks can't starve the nightly. Each is counted by where it came from.
  ENRICH_USAGE = "brave_enrich_searches".freeze
  ENRICH_FIELD = "enrich_field".freeze
  FIELD_RESULTS = 3
  FIELD_REST = 7.days
  def self.enrich_searches_per_day = ENV.fetch("ENRICH_SEARCHES_PER_DAY", 40).to_i

  # The recorded search for this company's field in the last week (its rest), or nil.
  def field_search_run(id, field)
    CrawlRun.where(source_kind:, stage: "crawl", started_at: FIELD_REST.ago..).where("stats @> ?", { ENRICH_FIELD => "#{id}:#{field}" }.to_json)
      .order(:started_at).last
  end

  # The top results for a search about one field of the company, as [status, urls]: :ok (searched now), :rested
  # (searched in the last week: that search's results again, so a request that waited can still read them), :capped
  # (today's limit or Brave's is reached) or :failed (Brave couldn't be asked). Nothing is fetched here. A result's host is
  # not narrowed to the company's own: any page can carry a fact, and each fact is checked against its own quote.
  def search_field(id, field, query)
    if (earlier = field_search_run(id, field))
      return [ :rested, Array(earlier.stats["urls"]) ]
    end
    return [ :failed, [] ] if @search_key.blank? && @search.nil?
    return [ :capped, [] ] if counted_today(STOPPED).positive?

    run = reserve(ENRICH_USAGE, self.class.enrich_searches_per_day, ENRICH_FIELD => "#{id}:#{field}", "source" => "click")
    return [ :capped, [] ] unless run

    Rails.logger.info("[lead_finder] Brave Enrich search #{counted_today(ENRICH_USAGE)}/#{self.class.enrich_searches_per_day} today")
    wait = @@last_search && (SEARCH_GAP - (Process.clock_gettime(Process::CLOCK_MONOTONIC) - @@last_search))
    @sleeper.call(wait) if wait&.positive?
    @@last_search = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    @search_failed = false
    # Addresses as Source stores them (a homepage without its slash), so a page read from the search is known to be one found by it.
    # Our own pages are dropped before the count, so they never take a result's place.
    urls = (@search || method(:brave)).call(query).reject { |url| Source.ours?(url) }.first(FIELD_RESULTS).map { |url| Source.bare_homepage(url.to_s.strip) }.uniq
    return [ :failed, [] ] if @search_failed

    run.update!(stats: run.stats.merge("urls" => urls))
    [ :ok, urls ]
  rescue *DataQuality::Fetcher::NETWORK_ERRORS
    # Best effort: a network failure (DNS, a reset, TLS) never aborts the click.
    [ :failed, [] ]
  end

  def find_sites(limit: SITES_PER_NIGHT)
    tried = tried_sites
    # A pending company whose proposing claim DQ rejected is junk: never searched for (DQ, 19 Nov).
    rejected = Candidate.where(kind: "organization", subject_type: "Organization", dq_recommendation: "reject").pluck(:subject_id).to_set
    # Left out in the query, before the limit: hundreds of tried or rejected
    # pending companies would otherwise fill it and hide the verified ones.
    due = @directory.organizations_without_website(limit:, except: tried | rejected)
    due.to_h { |id, name| [ id, find_site(id, name) ] }
  end

  def find_site(id, name)
    return outcome(:retry, name:, reason: "Today's limit of #{FINDS_PER_DAY} finds is reached", found: {}) unless reserve(FINDS, FINDS_PER_DAY)

    # Already in the directory from a US official source (an NRC docket, a DOE
    # award), which shows its US operations: its own site needn't (DQ, 19 Nov:
    # Rolls-Royce SMR, Moltex, Candu, Blykalla).
    # A university's or national lab's home page, or a power buyer's, rarely
    # says nuclear: for those only, the page need only name it (Tosin, 20 Nov).
    @us_shown_elsewhere, @hints, found = true, "", { "name" => name }
    @power_buyer = power_buyer?(id, name)
    @search_failed = @search_capped = false
    @site_for_pending = true
    @release_links = @given_links = []
    @release_quotes = {}
    result = nil
    candidates_for(name, [], found).each do |website|
      # Another company's site is never this one's.
      next if @directory.organization(domain: URI(website).host)

      verdict, page, why = verify(name, website)
      (found["checked"] ||= []) << { "verdict" => verdict.to_s, "why" => why }.merge(found.key?("searched") ? {} : { "website" => website })
      next unless verdict == :ok

      # The claim is for this company itself, whatever name the page uses (Copilot).
      result = propose(name, website, page, found, organization_id: id)
      break
    end
    result ||= if (@search_failed || @search_capped) && !found["checked"]
      outcome(:retry, name:, reason: @search_capped ? "Today's search limit is reached; tried again next run" : "The search service was busy; tried again next run", found:)
    else
      unconfirmed(name, nil, "No website found", found)
    end
    # A week's rest only after a completed attempt: a blocked one comes back next run (Copilot).
    # What each search came to, for the misses breakdown (PM, 20 Nov): the
    # verdicts, with the host only for a site not from Brave (its terms: results are never kept).
    unless result.outcome == :retry
      checked = Array(found["checked"]).map { |check| { "host" => (URI(check["website"]).host if check["website"]), "verdict" => check["verdict"] }.compact }
      CrawlRun.create!(source_kind:, stage: "crawl", status: "succeeded", finished_at: Time.current,
        stats: { SITE_FOR => id, "site_outcome" => result.outcome.to_s, "searched" => found["searched"], "checked" => checked }.compact)
    end
    result
  end

  def find(lead_id, input: nil)
    lead = @directory.lead(lead_id) or raise ArgumentError, "No lead #{lead_id}"
    unless reserve(FINDS, FINDS_PER_DAY)
      # Not a try (Infra): the lead waits for tomorrow with its tries untouched.
      return outcome(:retry, name: input.presence || lead.name, reason: "Today's limit of #{FINDS_PER_DAY} finds is reached; tried again tomorrow", found: {})
    end
    lead = lead.with(name: input) if input.present?
    @power_buyer = @site_for_pending = false
    @us_shown_elsewhere = person_added = lead.keys.to_a.any? { |key| key.match?(PERSON_KEYS) }
    @look_inside = person_added || lead.keys.to_a.any? { |key| key.match?(LIST_KEYS) }
    @pages_capped = false
    # What a person said about it ("Austin microreactor startup"; Backend #806), for the search.
    @hints = Array(lead.respond_to?(:hints) ? lead.hints : nil).join(" ").squish.first(80)
    found = {}
    @release_quotes = {}
    name, links = read_input(lead)
    # A staging or preview link is never read, not even for the site's name (Copilot, #932).
    staging, links = links.partition { |link| staging_host?(link) }
    # The company's own releases on a wire site, and its own pages a person gave, for its US status (DQ, 27 Nov);
    # never a staging link (Copilot).
    @release_links = links.select { |link| (URI.parse(link).host.to_s.downcase rescue "").match?(NEWS_HOSTS) }
    @given_links = links
    found["checked"] = staging.map { |link| { "verdict" => "staging", "why" => "#{URI(link).host} is a staging or preview host", "website" => link } } if staging.any?
    # A website alone: the name the site gives itself (its og:site_name, else its title's first part).
    name ||= site_name(links)
    found["name"] = name
    if name.blank?
      return unconfirmed(name, nil, found["checked"] ? "No company name to look for (#{checked_summary(found)})" : no_name_reason, found)
    end

    if (known = @directory.organization(name:))
      return outcome(:duplicate, name:, organization_id: known.id, reason: "Already listed", found:)
    end

    candidates_for(name, links, found).each do |website|
      if (known = @directory.organization(domain: URI(website).host))
        return outcome(:duplicate, name:, website:, organization_id: known.id, reason: "Its website is already listed", found:)
      end
      verdict, page, why = verify(name, website)
      if verdict == :listed
        return outcome(:duplicate, name:, website: @listed[:website], organization_id: @listed[:organization_id], reason: why, found:)
      end
      # A lead a person typed, or from an industry list: the sentence may be on another page of its site (DQ, 20 Nov: Fluor's nuclear page).
      # Any lead whose home page passed: the sentence may be on its investor or about page (#1015: Deep Fission, Hadron).
      if page && ((@look_inside && verdict == :not_nuclear) || (verdict == :ok && !nuclear_sentence?(page, name))) && (inner = nuclear_page(page, name))
        # verify stops at "no nuclear work", before its US check.
        us = verdict == :ok || @us_shown_elsewhere || us_shown?(page, name)
        verdict, page, why = us ? [ :ok, inner, nil ] : [ :not_us, page, NOT_US ]
      end
      (found["checked"] ||= []) << { "verdict" => verdict.to_s, "why" => why }.merge(found.key?("searched") ? {} : { "website" => website })
      next unless verdict == :ok
      # No such sentence on its own site: its own wire release's About section may give it (#1021: NuCube).
      if !nuclear_sentence?(page, name) && (release, = release_with_quote(name))
        return propose(name, website, page, found, release:)
      end

      # A page left unread for today's limit may have it: tomorrow, not one of its tries.
      return outcome(:retry, name:, reason: PAGES_CAPPED, found:) if @pages_capped && !nuclear_sentence?(page, name) && !we_sentence(page, name)

      return propose(name, website, page, found)
    end
    # Today's searches used up, or Brave's limit hit: the lead waits for tomorrow, not one of its tries
    # (Backend, 10 Nov). "search limit" in the reason is what the health check counts (#821).
    return outcome(:retry, name:, reason: "Today's search limit is reached; tried again tomorrow", found:) if @search_capped && !found["checked"]
    return outcome(:retry, name:, reason: "The search service was busy; tried again later", found:) if @search_failed && !found["checked"]

    return outcome(:retry, name:, reason: PAGES_CAPPED, found:) if @pages_capped

    unconfirmed(name, nil, found["checked"] ? "No site checked out as this US nuclear company (#{checked_summary(found)})" : "No website found", found)
  end

  # The pending company, from the verified home page.
  def extract(source, _run)
    name = source.title.to_s.squish
    return release_claim(source, name) if source.url.include?(RELEASE_MARK)
    return [] if !source.url.end_with?(LEAD_MARK) || name.blank? || source.content_text.blank?

    # A site found for a company already listed (a pending one) is claimed for
    # that company by its own name, so Match can't give it to another (Copilot);
    # for a university, national lab or power buyer the sentence need only name it (Tosin, 20 Nov).
    target = (@directory.organization(id: source.enrich_organization_id) if source.enrich_organization_id)
    sentences = self_naming_sentences(source, name)
    proof = sentences.select { |sentence| nuclear_work?(sentence, brand(name)) } + [ we_sentence(source, name) ].compact
    quote = (proof_first(proof).first || (sentences.first if target && (institution?(source.url.delete_suffix(LEAD_MARK)) || power_buyer?(target.id, target.name)))) or return []
    claimed = target ? target.name : page_name(quote.strip, name, site_names(source))
    [ { kind: "organization", quote: quote.strip, payload: { "name" => claimed, "website" => "https://#{URI(source.url).host}" } } ]
  end

  # The name as the company's own page writes it: the name as matched in
  # its quote, in the page's own capitals ("cameco" typed is "Cameco"), plus
  # following capitalised words only when the page's own title or site name
  # carries the longer phrase ("Fresh Fission America"). Never the text
  # someone typed (Backend, 18 Nov), never a heading's other words, a
  # possessive or a full stop (Copilot).
  def page_name(quote, name, site_names = [])
    matched = quote[/(?<![[:alnum:]])(?i:#{Regexp.escape(name.to_s.squish)})(?![[:alnum:]])/] ||
      quote[/(?<![[:alnum:]])(?i:#{Regexp.escape(brand(name))})(?![[:alnum:]])/] or return name
    after = quote[(quote.index(matched) + matched.length)..].to_s
    words = after.scan(/\A(?:\s+[A-Z][[:alnum:]&-]*)+/).first.to_s.split
    words.each_index.reverse_each do |count|
      longer = [ matched, *words.first(count + 1) ].join(" ")
      return longer if site_names.any? { |site| site.match?(/(?<![[:alnum:]])#{Regexp.escape(longer)}(?![[:alnum:]])/i) }
    end
    matched
  end

  # Brave's candidate sites for a name, within the same daily search limit
  # (Data Quality's pass, #998, after this finder couldn't confirm one).
  # Results are only candidates: never kept, as Brave's terms require.
  def search_sites(name) = search(name)

  # Whether a page read is the company's own site under any of its names
  # (its title, og:site_name, first h1, header logo, or its address): for the
  # checker's website rule and Data Quality's pass (#998; aliases too).
  def own_site_for?(page, names) = Array(names).compact_blank.any? { |name| own_site?(page, name) }

  # A page through this finder's Fetcher (robots, blocks, once a day), or nil; never a staging or preview host.
  def read_page(url) = (snapshot(url) unless staging_host?(url))

  # The page's own names for itself: its og:site_name and its title.
  def site_names(source)
    doc = Nokogiri::HTML(source.content_text)
    [ doc.at_css("meta[property='og:site_name']")&.[]("content"), doc.at_css("title")&.text ].compact.map(&:squish)
  end

  def source_facts(source)
    if source.url.include?(RELEASE_MARK)
      # The release states the company's nuclear work, never its website, which came from the company's own site (Copilot).
      return "This is a company's own press release on a wire service, read only for the sentence in its own \"About\" " \
        "section that names the company and its nuclear work. It isn't evidence for the company's website."
    end

    "This is a company's own home page, or another page of its own website, read to confirm the company a lead names: its name, its website and that it " \
      "does nuclear work. The website is #{source.title}'s own, so \"we\" and \"our\" on it mean #{source.title}."
  end

  private
    # The name without its legal ending ("Fermi Inc." is "Fermi"), as a whole
    # word, so a page that writes the brand alone still names it (Infra, 18 Nov).
    LEGAL_ENDING = /[,\s]+(?:inc|llc|l\.l\.c|corp|corporation|co|company|ltd|limited|plc|lp)\.?\z/i
    def brand(name) = name.to_s.squish.sub(LEGAL_ENDING, "").presence || name.to_s

    # The full name as a whole word (any length: "GSE"), else the name
    # without its legal ending, when that's at least 4 letters (Copilot).
    def names?(text, name)
      whole = ->(wanted) { text.match?(/(?<![[:alnum:]])#{Regexp.escape(wanted)}(?![[:alnum:]])/i) }
      full = name.to_s.squish
      return true if full.present? && whole.(full)

      wanted = brand(name)
      wanted != full && wanted.length >= 4 && whole.(wanted)
    end

    # A home page with no address: its own contact or about page (at most two, robots and spacing as always) may show one.
    CONTACT = %r{contact|about|company|locations?|offices?|investors?}i
    def blocks(html) = readable(html).css("p, li, h1, h2, h3, h4").map { |node| node.xpath(".//text()").map(&:text).join(" ").squish }

    # The page without its code (noscript stays: some sites write only there, #1015). A style tag inside a heading had put its
    # code in a quote, which then wasn't found on the page (Data Quality, 1 Jan 2027: burnsmcd.com).
    def readable(html) = Nokogiri::HTML(html.to_s).tap { |doc| doc.css("script, style, template").remove }

    # A full stop ends a sentence, except a legal ending's when the sentence goes on in lower case: "NuCube Energy,
    # Inc. is an advanced-nuclear …" is one (#1021), "… NuCube Energy, Inc. Acme Grid develops …" two (Copilot).
    SENTENCE_END = /(?<=[.!?])\s+(?![a-z])|(?<=[.!?])(?<!\bInc\.)(?<!\bCorp\.)(?<!\bCo\.)(?<!\bLtd\.)(?<!\bLLC\.)\s+/
    def naming_sentences(blocks, name) = blocks.flat_map { |block| block.split(SENTENCE_END) }.select { |sentence| names?(sentence, name) }

    def nuclear_sentence?(page, name) = self_naming_sentences(page, name).any? { |sentence| nuclear_work?(sentence, brand(name)) }

    # "We provide support to the operating nuclear fleet": the site is the company's own (own_site?), so "we" is the
    # company (Data Quality, 28 Dec 2026). Stricter words than a sentence that names it: a metal shop's "our reactors"
    # are often chemical ones, and "our fusion of design and technology" is no fusion. Never a customer's words.
    WE = /\b(?:we|our)\b/i
    WE_NUCLEAR = /\b(?:nuclear|uranium|fission|fusion (?:energy|power|reactors?|plants?)|microreactors?|HALEU|TRISO)\b/i
    # Someone else's words, or a hospital's kind of nuclear.
    QUOTED = /["\u201C\u201D]/
    MEDICAL = /\bnuclear[ -](?:medicine|imaging|cardiology|pharmac\w+)/i
    CUSTOMER_WORDS = "ancestor-or-self::blockquote or ancestor-or-self::*[contains(@class, 'testimonial') or contains(@class, 'quote')]".freeze
    def we_sentence(page, name)
      # "Our team at Acme Nuclear sells solar panels": its name alone is no nuclear work.
      own_names = Regexp.union([ name.to_s.squish, brand(name), *short_names(page, name) ].compact_blank.sort_by { |each_name| -each_name.length }.map { |each_name| /#{Regexp.escape(each_name)}/i })
      readable(page.content_text).xpath("//p[not(#{CUSTOMER_WORDS})] | //li[not(#{CUSTOMER_WORDS})]")
        .flat_map { |node| node.xpath(".//text()").map(&:text).join(" ").squish.split(SENTENCE_END) }
        .select { |sentence| sentence.length.between?(20, 400) && sentence.match?(WE) && !sentence.match?(QUOTED) && !sentence.match?(NO_WORK) }
        .select { |sentence| certified?(sentence) || sentence.gsub(own_names, " ").gsub(MEDICAL, " ").gsub(OTHER_NUCLEAR, " ").match?(WE_NUCLEAR) }
        .then { |sentences| proof_first(sentences).first }
    end

    # Sentences naming the company by its name or by the short name its own site uses for itself (#987: "FANCO is
    # not merely developing a reactor" on First American Nuclear's home page).
    def self_naming_sentences(page, name)
      found = blocks(page.content_text)
      ([ name ] + short_names(page, name)).flat_map { |each_name| naming_sentences(found, each_name) }.uniq
    end

    # "First American Nuclear (FANCO)" in the text, or the capitals of its header logo's file or alt ("FANCO-logo.svg"),
    # kept only when they start with the name's initials, so a partner's logo never counts.
    def short_names(page, name)
      initials = (brand(name).downcase.scan(/[[:alnum:]]+/) - NAME_FILLER).map { |word| word[0] }.join
      return [] if initials.length < 2

      doc = Nokogiri::HTML(page.content_text)
      found = visible_text(page).scan(/#{Regexp.escape(brand(name))}[^(]{0,12}\(([A-Z][A-Za-z]{1,9})\)/i).flatten
      found += doc.css("header img, nav img, a[href='/'] img").flat_map { |img| "#{File.basename(img['src'].to_s, '.*')} #{img['alt']}".scan(/\b[A-Z]{2,10}\b/) }
      found.uniq.select { |short| short.downcase.start_with?(initials) }
    end

    NUCLEAR_LINK = /nuclear|reactor|fission|\bsmr/i
    # Pages a company describes its work on, besides its contact, about and investor pages.
    WORK = /quality|certif|mission|who we are|who-we-are|what we do|what-we-do|industr|markets?|sectors?/i
    # Up to 3 pages of the same site whose link or address says nuclear (from its sitemap when its home page links
    # none), then its contact, about or investor pages, where a company often says what it builds (#1015), then its
    # quality, mission and markets pages: the first with a sentence naming the company and its nuclear work, else the first saying
    # "we" do it. The daily budget, not a cap here, limits how many are read (Copilot).
    def nuclear_page(home, name)
      links = own_links(home, NUCLEAR_LINK, 3)
      links = sitemap_links(home) if links.empty? && @look_inside
      ours = nil
      (links + own_links(home, CONTACT, 3) + own_links(home, WORK, 3)).uniq.each do |url|
        break @pages_capped = true unless reserve(NUCLEAR_PAGES, NUCLEAR_PAGES_PER_DAY)

        page = snapshot(url) or next
        return page if nuclear_sentence?(page, name)

        ours ||= page if we_sentence(page, name)
      end
      ours
    end

    SITEMAP_BYTES = 1.megabyte
    # Up to 3 nuclear pages from the site's sitemap.xml, or from the one for its pages when that's an index. Read only
    # for its addresses, never stored: company_pages keeps its own copy.
    def sitemap_links(home)
      base = home.final_url.presence || home.url
      host = URI(base).host.to_s.downcase.delete_prefix("www.")
      read = lambda do |url|
        next [] unless URI(url).host.to_s.downcase.delete_prefix("www.") == host
        next (@pages_capped = true) && [] unless reserve(NUCLEAR_PAGES, NUCLEAR_PAGES_PER_DAY)

        response = @fetcher.get(url, max_bytes: SITEMAP_BYTES)
        response.kind == :ok ? response.body.scan(%r{<loc>\s*(?:<!\[CDATA\[)?\s*(https?://[^\s<\]]+)}i).flatten : []
      rescue URI::Error
        []
      end
      found = read.(URI.join(base, "/sitemap.xml").to_s)
      if found.any? && found.all? { |url| url.match?(/\.xml(?:\.gz)?\z/i) }
        pages = found.find { |url| url.match?(/page[^\/]*\.xml\z/i) }
        found = pages ? read.(pages) : []
      end
      found.select do |url|
        uri = URI(url)
        uri.host.to_s.downcase.delete_prefix("www.") == host && uri.path.match?(NUCLEAR_LINK) && !uri.path.match?(%r{/(?:news|blog|press|events?|careers?|jobs?)/})
      rescue URI::Error
        false
      end.sort_by(&:length).first(3)
    rescue URI::Error
      []
    end

    # The company's own pages show it's a US company (DATA.md, "Is it a US company?"): the home page, up to three of
    # its contact, about or investor pages, a second domain of the same brand it links to (terrestrialusa.com to
    # terrestrialenergy.com) with that domain's contact or about pages, and the company's own wire releases among
    # the lead's links. A listing counts with incorporation from any of them.
    def us_shown?(home, name)
      texts = [ visible_text(home), structured_address(home, name) ].compact
      read = lambda do |page|
        next false unless page

        texts.push(visible_text(page), *structured_address(page, name))
        us_text?(texts.join("\n"))
      end
      return true if us_text?(texts.join("\n"))
      return true if given_pages(home).any? { |url| read.(snapshot(url)) }
      return true if own_links(home, CONTACT, 3).any? { |url| read.(snapshot(url)) }

      if (other = brand_domain(home, name)) && (page = snapshot(other))
        return true if read.(page) || own_links(page, CONTACT, 2).any? { |url| read.(snapshot(url)) }
      end
      own_releases(name).any? { |about| texts << about && us_text?(texts.join("\n")) }
    end

    # Where it's incorporated or registered is never its headquarters (DATA.md): "incorporated in Wilmington,
    # Delaware" is left out before looking for a US address, up to the next "and" (Copilot).
    # "Formed" is incorporation only before a place or "under the laws of", never before a year: "formed in 2019 in
    # Austin, Texas" is where it was founded (#994, DQ).
    INCORPORATION_CLAUSE = /\b(?:(?:incorporated|registered|organized)\s+(?:in|under)|formed\s+(?:under|in\b(?!\s+\d{4}\b)))\b(?:(?!\band\b)[^.;])*/i
    # The address in the page's own structured data (JSON-LD), as "Charlotte, NC 28217, United States", only from an
    # Organization or Corporation block whose name is the company's: never a parent's or a partner's on the page (DQ, #1015).
    ORGANIZATION_TYPES = %w[Organization Corporation LocalBusiness].freeze
    def structured_address(page, name)
      blocks = Nokogiri::HTML(page.content_text).css("script[type='application/ld+json']").flat_map do |script|
        data = begin
          JSON.parse(script.text)
        rescue JSON::ParserError
          next []
        end
        [ data ].flatten.flat_map { |item| item.is_a?(Hash) && item["@graph"].is_a?(Array) ? item["@graph"] : [ item ] }
      end
      # The whole name, legal ending and punctuation aside: never "Energy" or "Hadron Energy Holdings" for Hadron Energy (Copilot).
      wanted = @directory.normalize_organization_name(name)
      own = blocks.select do |block|
        block.is_a?(Hash) && (Array(block["@type"]) & ORGANIZATION_TYPES).any? && block["name"].is_a?(String) &&
          @directory.normalize_organization_name(block["name"]) == wanted
      end
      addresses = own.flat_map { |block| [ block["address"] ].flatten }.select { |address| address.is_a?(Hash) }
      lines = addresses.filter_map do |address|
        country = address["addressCountry"].is_a?(Hash) ? address["addressCountry"]["name"] : address["addressCountry"]
        # An address stated in another country is never US evidence ("Perth, WA 6000, AU"; Copilot).
        next if country.present? && !country.to_s.match?(/\A(?:US|USA|U\.S\.A?\.?|United States(?: of America)?)\z/i)

        country = "United States" if country.present?
        place = [ address["addressLocality"], [ address["addressRegion"], address["postalCode"] ].compact.join(" ").presence ].compact.join(", ")
        [ place.presence, country.presence ].compact.join(", ")
      end
      lines.compact_blank.join("\n").presence
    end

    def us_text?(text)
      located = text.gsub(INCORPORATION_CLAUSE, " ")
      located.match?(US) || located.match?(US_HQ_REGION) || (text.match?(US_LISTING) && text.match?(US_INCORPORATION))
    end

    # Pages of this site the lead itself links to (a story stating its headquarters; DQ, 27 Nov), never the home page.
    def given_pages(home)
      base = home.final_url.presence || home.url
      host = URI(base).host.to_s.downcase.delete_prefix("www.")
      Array(@given_links).select do |url|
        (URI(url).host.to_s.downcase.delete_prefix("www.") == host rescue false) && Source.bare_homepage(url) != Source.bare_homepage(base)
      end.first(2)
    rescue URI::Error
      []
    end

    # Links on a page to the same site whose address or text matches, never the page itself (Copilot).
    def own_links(home, pattern, limit)
      base = home.final_url.presence || home.url
      host = URI(base).host.to_s.downcase.delete_prefix("www.")
      Nokogiri::HTML(home.content_text).css("a[href]").filter_map do |link|
        url = URI.join(base, link["href"].to_s).to_s.split("#").first rescue next
        uri = URI(url)
        url if uri.host.to_s.downcase.delete_prefix("www.") == host && "#{uri.path} #{link.text}".match?(pattern) &&
          Source.bare_homepage(url) != Source.bare_homepage(base)
      end.uniq.first(limit)
    rescue URI::Error
      []
    end

    # Another domain of the same brand that the company's own page links to (DQ, 27 Nov): its address carries the name.
    def brand_domain(home, name)
      base = home.final_url.presence || home.url
      host = URI(base).host.to_s.downcase.delete_prefix("www.")
      doc = Nokogiri::HTML(home.content_text)
      # Its links, and the address it gives as its own (canonical, og:url) on a page drawn by script (#1015: Terrestrial).
      hrefs = doc.css("a[href]").map { |link| link["href"] } + doc.css("link[rel~='canonical'][href]").map { |link| link["href"] } +
        doc.css("meta[property='og:url'][content]").map { |meta| meta["content"] }
      hrefs.each do |href|
        uri = (URI.join(base, href.to_s) rescue next)
        other = uri.host.to_s.downcase
        next unless uri.is_a?(URI::HTTPS) && other.present? && other.delete_prefix("www.") != host
        next if other.match?(NOT_OWN) || other.match?(NEWS_HOSTS) || staging_host?(uri.to_s) || !host_names?(uri.to_s, name)

        return "https://#{other}"
      end
      nil
    rescue URI::Error
      nil
    end

    # The company's own words in a wire release among the lead's links (DQ, 27 Nov): only the text of its own
    # "About <Company>" section, so a partner's release with both companies' About sections never lends the
    # partner's address (Copilot). Returns that text for each release that has one.
    ABOUT_HEADING = /\AAbout\s+([^:]{2,80}?)\s*:?\z/
    def own_releases(name)
      Array(@release_links).first(2).filter_map do |url|
        page = snapshot(url) or next
        nodes = readable(page.content_text).css("p, h2, h3, h4, b, strong, li")
        start = nodes.index { |node| (about = node.text.squish[ABOUT_HEADING, 1]) && (names?(about, name) || names?(name, brand(about))) } or next
        section = nodes[(start + 1)..].take_while { |node| !node.text.squish.match?(ABOUT_HEADING) }
        section.map { |node| node.text.squish }.join("\n").presence
      end
    end

    # The sentence naming the company and its nuclear work in its own wire release (#1021; DQ's rule, DATA.md section 5):
    # only from the release's "About <Company>" section, whose heading is the lead's whole name, legal ending and
    # punctuation aside (as #1016's JSON-LD), or its "Company Background" when that About section is the release's only
    # one (not a joint release). Never the release's body, a partner's About section, or the wire site's own text.
    # A section is the blocks after its heading in the same container, up to the next heading of any kind (Copilot):
    # never a contact section, a related story or the site's footer.
    BACKGROUND_HEADING = /\A(?:Company\s+)?Background\s*:?\z/i
    def release_quote(page, name)
      wanted = @directory.normalize_organization_name(name)
      return if wanted.blank?

      parts = release_parts(page)
      abouts = parts.each_index.select { |i| parts[i][:heading]&.match?(ABOUT_HEADING) }
      own = abouts.find { |i| @directory.normalize_organization_name(parts[i][:heading][ABOUT_HEADING, 1]) == wanted } or return
      texts = section(parts, own)
      if abouts.one?
        background = parts.index { |part| part[:heading]&.match?(BACKGROUND_HEADING) }
        texts += section(parts, background) if background
      end
      naming_sentences(texts, name).find { |sentence| nuclear_work?(sentence, brand(name)) }
    end

    # The page's blocks in order, none inside another (Copilot): { heading:, text:, parent: }. A heading is an h2-h6,
    # or a block that is only bold text; a block that starts with a bold "About NuCube Energy" is that heading, then
    # its text. Text is joined as visible_text joins it, so a quote taken here is found there (Copilot).
    BLOCK_TAGS = %w[p li h2 h3 h4 h5 h6].freeze
    def release_parts(page)
      text_of = ->(nodes) { nodes.flat_map { |node| node.text? ? [ node.text ] : node.xpath(".//text()").map(&:text) }.join(" ").squish }
      readable(page.content_text).css(BLOCK_TAGS.join(", ")).reject { |node| node.ancestors.any? { |up| BLOCK_TAGS.include?(up.name) } }
        .flat_map do |node|
          text = text_of.([ node ])
          next [] if text.blank?
          next [ { heading: text, parent: node.parent } ] if node.name.match?(/\Ah\d\z/)

          children = node.children.reject { |child| child.text? && child.text.strip.empty? }
          lead = children.first
          bold = lead && %w[b strong].include?(lead.name) ? text_of.([ lead ]) : nil
          next [ { heading: text, parent: node.parent } ] if bold == text
          next [ { heading: bold, parent: node.parent }, { text: text_of.(children.drop(1)), parent: node.parent } ] if bold&.match?(ABOUT_HEADING) || bold&.match?(BACKGROUND_HEADING)

          [ { text:, parent: node.parent } ]
        end
    end

    def section(parts, start)
      parts[(start + 1)..].take_while { |part| part[:heading].nil? && part[:parent] == parts[start][:parent] }.map { |part| part[:text] }.compact_blank
    end

    # The first of the lead's own wire releases with that sentence: [page, quote], or nil. Read once per find.
    def release_with_quote(name)
      @release_quotes ||= {}
      return @release_quotes[name] if @release_quotes.key?(name)

      @release_quotes[name] = Array(@release_links).select { |url| wire?(url) }.first(2).lazy.filter_map do |url|
        page = snapshot(url) or next
        next unless wire?(page.final_url.presence || page.url)

        (quote = release_quote(page, name)) && [ page, quote ]
      end.first
    end

    # A wire service that carries companies' own releases (DATA.md section 5), not a news site that reports on them.
    WIRE_HOSTS = /(?:\A|\.)(?:prnewswire|businesswire|globenewswire)\.com\z/
    def wire?(url) = (URI.parse(url.to_s).host.to_s.downcase rescue "").match?(WIRE_HOSTS)

    # The claim from a release copied for a lead (#1021): the quote from its own About section, the website the
    # company's own site, which passed the own-site check, and a note saying where the quote came from.
    def release_claim(source, name)
      site = source.url.split(RELEASE_MARK, 2).last.to_s
      return [] if name.blank? || site.blank? || source.content_text.blank?

      quote = release_quote(source, name) or return []
      [ { kind: "organization", quote: quote.strip, notes: "The nuclear-work quote is from #{name}'s own release on " \
          "#{URI(source.url).host}, not its website (#{site}), which names it as its own",
        payload: { "name" => page_name(quote.strip, name), "website" => "https://#{site}" } } ]
    end

    # Each checked site's verdict, for the lead's note (Backend keeps only the
    # reason): "acme.com: not US; a search result: not named". A search
    # result's address is never kept (Brave's terms), only its verdict.
    VERDICTS = { "staging" => "staging host", "not_us" => "not US", "not_nuclear" => "no nuclear work", "not_named" => "not named", "not_found" => "unreadable" }.freeze
    def checked_summary(found)
      found["checked"].map do |check|
        site = check["website"] ? URI(check["website"]).host.to_s.delete_prefix("www.") : "a search result"
        "#{site}: #{VERDICTS.fetch(check['verdict'], check['verdict'])}"
      end.join("; ")
    end

    # Nuclear work stated beyond the company's own name ("Fresh Fission" alone isn't).
    def nuclear?(text, name) = text.gsub(/#{Regexp.escape(name)}/i, " ").then { |rest| rest.gsub(OTHER_NUCLEAR, " ").match?(NUCLEAR) || certified?(rest) }

    # The same, in one sentence that doesn't deny it or only advertise a job (Data Quality, 28 Dec 2026).
    def nuclear_work?(sentence, name) = nuclear?(sentence, name) && !sentence.match?(NO_WORK)

    # Words that say nuclear and aren't nuclear industry work: a road builder's gauge, a chemist's scanner.
    OTHER_NUCLEAR = /\bnon-?\s?nuclear\b|\bnuclear[ -](?:famil\w+|magnetic resonance|(?:moisture[ \/-]*)?densit\w+|gauges?)/i
    # "Not only", "not merely" and "formerly known as" deny nothing.
    DENIAL = /\bnot\b(?! (?:only|merely|just|simply|limited))|\bcannot\b|n['\u2019]t\b|\b(?:never|no longer|neither|(?:have|has|had) no|no nuclear|no involvement|ceased|discontinued)\b|\bsold (?:our|its|their)\b|\bformerly (?!known|called|named|\w+ (?:as|by|at|in)\b)(?:\w+ed|made|built|sold|ran|did)\b/i
    HIRING = /\b(?:hiring|recruiting|job openings?|apply now)\b|\b(?:looking for|seeking) [^.;]*\b(?:engineer|operator|technician|welder|manager|inspector)s?\b/i
    NO_WORK = Regexp.union(DENIAL, HIRING)

    # The nuclear quality rules a supplier works to or is certified for: the strongest proof on its own site, so a
    # sentence stating one is quoted first (Tosin, 28 Dec 2026: "they must show nuclear … certified"). It is still the
    # company's own claim, not a certificate.
    N_STAMP = /N(?:PT|[ASV3])?/
    CERTIFIED = /\bNQA[ -]?1\b|\b#{N_STAMP}(?:(?:, | and | & |, and )#{N_STAMP})*[ -]?stamps?\b|\bASME III\b|\bASME\b[^.;]{0,60}?\b(?:Section|Sec\.?) ?III\b|\b10 ?CFR ?(?:Part ?)?50[,\s(]*App(?:endix|\.)? ?B\b|\bAppendix B (?:to|of) 10 ?CFR\b/i
    # One it only plans for, or is waiting for, isn't one it has.
    PLANNED = /\b(?:working towards?|plan(?:s|ning)?|pursu(?:e|es|ing)|seek(?:s|ing)?|in the process of|will (?:be|become|have|obtain|earn)|intend(?:s|ing)?|expect(?:s|ing)?|aim(?:s|ing)?|on track|prepar(?:e|es|ing)|appl(?:ied|ying) for|goal)\b[^.;]*#{CERTIFIED}|#{CERTIFIED}[^.;]*\b(?:pending|in progress|under ?way|goal)\b/i
    def certified?(text) = text.gsub(PLANNED, " ").match?(CERTIFIED)
    def proof_first(sentences) = sentences.partition { |sentence| certified?(sentence) }.flatten(1)

    def outcome(kind, name:, found:, website: nil, organization_id: nil, candidate_id: nil, reason: nil)
      Outcome.new(outcome: kind, candidate_id:, organization_id:, name:, website:, reason:, found:)
    end

    # A lead that is only a web address is named by its site: when that couldn't be read, say so and why
    # (Data Quality, 1 Jan 2027: two sites redirected to another company's, which the plain reason hid).
    def no_name_reason
      why = @last_read&.status_reason.presence
      why ? "Its website couldn't be read, so there's no company name to look for (#{why.truncate(200)})" : "No company name to look for"
    end

    def unconfirmed(name, website, reason, found) = outcome(:unconfirmed, name:, website:, reason:, found:)

    # The name to look for, and links to read: Tosin's raw input may be a link.
    def read_input(lead)
      links = lead.urls.dup
      name = lead.name.to_s.squish
      if name.match?(%r{\Ahttps?://}i)
        links.unshift(name)
        name = nil
      # A link alone, kept as its host and path ("nucube.energy"; CompanySuggestion.link_name): the site names it (#987).
      elsif name.match?(%r{\A[a-z0-9-]+(?:\.[a-z0-9-]+)+(?:/\S*)?\z}i) && links.any? { |link| link.downcase.include?(name.downcase.split("/").first) }
        name = nil
      end
      links.each do |link|
        slug = link[%r{linkedin\.com/company/([^/?#]+)}i, 1] and name ||= slug.tr("-_", " ").squish.titleize
      end
      [ name, links.reject { |link| link.match?(/linkedin\.com/i) } ]
    end

    # A website alone is named by the part of its title, og:site_name or header logo that its address carries
    # ("Home | NuCube Energy" on nucube.energy is "NuCube Energy"; #987), else its og:site_name, else its title's
    # first part that isn't "Home" or a page's own name. A name the page also writes in its text comes first, since the
    # check looks for it there (28 Dec 2026: "nutherm.com" and "beaudrey-edited" are titles, not names).
    GENERIC_TITLE = /\A(?:home(?: ?page)?|about(?: us)?|welcome|contact(?: us)?|index)\z/i
    def site_name(links)
      news = links.find { |link| (URI.parse(link).host.to_s.downcase rescue "").match?(NEWS_HOSTS) }
      return about_name(news) if news

      site = links.filter_map { |link| own_host(link) }.first or return
      page = home_page(site) or return
      doc = Nokogiri::HTML(page.content_text)
      split = ->(text) { text.to_s.split(/\s+[|\u2013\u2014-]\s+|:\s+/).map { |part| part.squish.sub(/\Awelcome to (?:the )?/i, "") } }
      site_name = doc.at_css("meta[property='og:site_name']")&.[]("content").to_s.squish.presence
      parts = split.(doc.at_css("title")&.text)
      logos = doc.css("header img[alt], nav img[alt]").map { |img| img["alt"].to_s.sub(/\s*logo\z/i, "").squish }
      fits = ->(part) { part.length.between?(2, 80) && !part.match?(GENERIC_TITLE) }
      address = page.final_url.presence || page.url
      text = visible_text(page)
      # "PMT Nuclear (Preferred Metal Technologies)" is also "PMT Nuclear".
      named = [ site_name, *split.(site_name), *parts, *logos, *copyright_names(doc) ].compact
        .flat_map { |part| [ part, part.sub(/\s*\([^)]*\)\z/, "") ] }.uniq.select { |part| fits.(part) && host_names?(address, part) }
      names, addresses = named.partition { |part| !part.match?(NOT_A_NAME) }
      names.find { |part| names?(text, part) } || names.first ||
        [ site_name, *parts ].compact.find { |part| fits.(part) && !part.match?(NOT_A_NAME) } || addresses.first
    end

    # A web address or a file name in a title: "nutherm.com", "beaudrey-edited".
    NOT_A_NAME = /\A\S+\.[a-z]{2,6}\z|\A[a-z0-9]+(?:-[a-z0-9]+)+\z/i
    # Who the page's footer says holds its copyright: "© 2026 Fauske & Associates, LLC. All rights reserved."
    COPYRIGHT = /(?:©|\(c\)|\bcopyright\b)(?:[\s©,|]|\(c\)|copyright|by\b|(?:19|20)\d\d|[-\u2013]|present)*(?<name>[[:upper:]\d][^©|]{1,80}?)(?=\.?\s*(?:\||©|\ball rights\b|\b(?:19|20)\d\d\b|\z)|\.\s+[[:upper:]])/i
    def copyright_names(doc)
      doc.xpath("//body//text()[contains(., '©') or contains(., 'opyright') or contains(., 'OPYRIGHT')]")
        .filter_map { |text| text.parent.text.squish.then { |line| line[COPYRIGHT, :name] if line.length < 400 }&.squish&.presence }
    end

    # A news page's single "About <Company>" heading names it.
    def about_name(url)
      page = snapshot(url) or return
      names = Nokogiri::HTML(page.content_text).css("p, h2, h3, h4, b, strong").filter_map { |node| node.text.squish[/\AAbout\s+([^:]{2,80}?)\s*:?\z/, 1] }.uniq
      names.first if names.one?
    end

    # Websites to check, in order: given, a news link's About paragraph, EDGAR, search.
    def candidates_for(name, links, found)
      sites = []
      links.each do |link|
        host = (URI.parse(link).host.to_s.downcase rescue "")
        next if host.blank?

        if host.match?(NEWS_HOSTS)
          sites.concat(about_links(link, name))
        elsif !host.match?(NOT_OWN)
          sites << "https://#{host}"
        end
      end
      found["given"] = sites.dup if sites.any?
      if sites.empty? && (edgar = edgar_website(name))
        found["edgar"] = edgar
        sites << edgar
      end
      if sites.empty?
        # Brave's terms forbid keeping search results: only how many were checked is noted, and only a site
        # that then checks out on its own home page is kept (as the company's website).
        results = search(name)
        found["searched"] = results.size if results.any?
        sites.concat(results)
      end
      sites.map { |site| university_home(site) }.uniq
    end

    # DOE's national labs' own domains (a .gov root).
    NATIONAL_LABS = %w[anl.gov bnl.gov fnal.gov inl.gov lanl.gov lbl.gov llnl.gov nrel.gov ornl.gov pnnl.gov sandia.gov
      srnl.gov netl.doe.gov ameslab.gov pppl.gov slac.stanford.edu jlab.org].freeze

    # Only a pending company's search, and only a university or national lab
    # (by the site's domain) or a power buyer (by its claims) (Tosin, 20 Nov).
    def nuclear_exempt?(website)
      @site_for_pending && (@power_buyer || institution?(website))
    end

    def institution?(website)
      host = URI(website).host.to_s.downcase.delete_prefix("www.")
      host.end_with?(".edu") || NATIONAL_LABS.include?(host)
    end

    # A claim naming it as the buyer in a power deal: offtake_with's from end,
    # offtakes_from a plant, or the power-buyer role; never a rejected one.
    def power_buyer?(id, name)
      claims = Candidate.where.not(status: "rejected").where(dq_recommendation: [ nil, "approve" ])
      claims.where(kind: "organization_role", subject_type: "Organization", subject_id: id).where("payload->>'role' = 'data_center_offtaker'")
        .or(claims.where(kind: "relationship").where("payload->>'relationship_type' = 'offtake_with' AND lower(payload->'from_organization'->>'name') = ?", name.downcase))
        .or(claims.where(kind: "facility_relationship").where("payload->>'relationship_type' = 'offtakes_from' AND lower(payload->'organization'->>'name') = ?", name.downcase))
        .exists?
    end

    # A lab's or program's .edu subdomain isn't the university's site: its home page is (DQ, 20 Nov).
    def university_home(site)
      host = (URI.parse(site).host.to_s rescue "")
      host.end_with?(".edu") && host.count(".") > 1 ? "https://#{host.split('.').last(2).join('.')}" : site
    end

    # The "About <name>" paragraph's own links on a news page.
    def about_links(url, name)
      page = snapshot(url) or return []
      doc = Nokogiri::HTML(page.content_text)
      heading = doc.css("p, h2, h3, h4, b, strong").find { |node| node.text.squish.match?(/\AAbout\s+#{Regexp.escape(name)}\b/i) } or return []
      paragraph = heading.name == "p" && heading.css("a[href]").any? ? heading : heading.xpath("following::p[1]").first
      Array(paragraph&.css("a[href]")).filter_map { |a| own_host(a["href"]) }
    end

    # SEC's ticker list (as the Form D plug-in stores it): an exact name, then its EDGAR record's website.
    def edgar_website(name)
      list = Source.find_by(url: DataQuality::Plugins::SecTickerCiks::TICKERS_URL)&.content_text or return
      wanted = name.downcase.gsub(/[^a-z0-9]+/, " ").squish
      entries = JSON.parse(list).values.select { |entry| entry["title"].to_s.downcase.gsub(/[^a-z0-9]+/, " ").squish.sub(/ (inc|corp|co|llc|ltd)\z/, "") == wanted.sub(/ (inc|corp|co|llc|ltd)\z/, "") }
      return unless entries.map { |entry| entry["cik_str"] }.uniq.one?

      record = snapshot(format(DataQuality::Plugins::CompanyPages::EDGAR, entries.first["cik_str"].to_i)) or return
      own_host(JSON.parse(record.content_text)["website"].to_s.then { |site| site.match?(%r{\Ahttps?://}i) ? site : "https://#{site}" })
    rescue JSON::ParserError
      nil
    end

    # Brave Search API: at most SEARCHES_PER_DAY a day, top results' own hosts.
    def search(name)
      return [] if @search_key.blank? && @search.nil?
      # Brave said the month's limit or the spend cap is reached: no more searches today (Infra).
      if counted_today(STOPPED).positive?
        @search_capped = true
        return []
      end
      unless reserve(USAGE, SEARCHES_PER_DAY)
        @search_capped = true
        return []
      end

      Rails.logger.info("[lead_finder] Brave search #{counted_today(USAGE)}/#{SEARCHES_PER_DAY} today; " \
        "#{self.class.searches_in(Date.current)} this month")
      wait = @@last_search && (SEARCH_GAP - (Process.clock_gettime(Process::CLOCK_MONOTONIC) - @@last_search))
      @sleeper.call(wait) if wait&.positive?
      @@last_search = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      urls = (@search || method(:brave)).call([ "\"#{name}\"", @hints.presence, "nuclear" ].compact.join(" "))
      urls.reject { |url| Source.ours?(url) }.first(SEARCH_RESULTS).filter_map { |url| own_host(url) }.uniq
    end

    # Takes one of today's places atomically (a transaction-scoped advisory lock), so two finders can't both take the last.
    # Each place is a recorded crawl run (never a search's results), so the cap and the monthly cost count from the database.
    def reserve(key, limit, extra = {})
      CrawlRun.transaction do
        CrawlRun.connection.execute("SELECT pg_advisory_xact_lock(#{Zlib.crc32("lead_finder:#{key}")})")
        next false if counted_today(key) >= limit

        CrawlRun.create!(source_kind:, stage: "crawl", status: "succeeded", finished_at: Time.current, stats: { key => 1 }.merge(extra))
      end
    end
    def counted_today(key) = CrawlRun.where(source_kind:, stage: "crawl", started_at: Time.current.all_day).where("stats ? '#{key}'").count

    def brave(query)
      uri = URI("#{SEARCH_API}?#{URI.encode_www_form(q: query, count: SEARCH_FETCH, country: 'us')}")
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 10, read_timeout: 20) do |http|
        http.get(uri.request_uri, { "X-Subscription-Token" => @search_key, "Accept" => "application/json",
          "User-Agent" => DataQuality::Fetcher::USER_AGENT })
      end
      return brave_failed(response) unless response.is_a?(Net::HTTPSuccess)

      Array(JSON.parse(response.body).dig("web", "results")).map { |result| result["url"].to_s }
    rescue JSON::ParserError, Net::OpenTimeout, Net::ReadTimeout
      @search_failed = true
      []
    end

    # Any answer but a success (or a plain 404) is a failure, never "no
    # website": the lead is :retry, not a try. A 402/403 (spend cap, key) or
    # a 429 with the month used up stops searching for the rest of the day (Infra).
    def brave_failed(response)
      code = response.code.to_i
      return [] if code == 404

      @search_failed = true
      month_left = response["X-RateLimit-Remaining"].to_s.split(",").map(&:strip)[1]
      if [ 402, 403 ].include?(code) || (code == 429 && month_left == "0")
        # Recorded in the database, so a restart doesn't search again today (Copilot).
        CrawlRun.create!(source_kind:, stage: "crawl", status: "succeeded", finished_at: Time.current, stats: { STOPPED => code })
        @search_capped = true
        Rails.logger.warn("[lead_finder] Brave: monthly limit reached (HTTP #{code}); no more searches today")
      end
      []
    end

    def own_host(href)
      host = (URI.parse(href.to_s.strip).host.to_s.downcase rescue "")
      return if host.blank? || host.match?(NOT_OWN) || host.match?(NEWS_HOSTS)

      "https://#{host}"
    end

    # [:ok | :listed | :staging | :not_found | :not_named | :not_nuclear | :not_us, page, why]
    def verify(name, website)
      # A web agency's staging or preview copy is never the company's website (#932: WSC on public-stag.3keysoft.com).
      return [ :staging, nil, "#{URI(website).host} is a staging or preview host" ] if staging_host?(website)
      # (The Fetcher never follows a redirect to another host, so the page's own host is the one checked.)
      page = home_page(website) or return [ :not_found, nil, "Couldn't read the site" ]
      text = visible_text(page)
      # A home page built by script shows almost nothing but links to the brand's main domain
      # (terrestrialusa.com to terrestrialenergy.com): that domain is checked, once, and becomes the source (Copilot).
      if text.length < SCRIPT_SHELL && !@following_brand && (main = brand_domain(page, name))
        # A brand already listed under its main domain is never proposed again (#994, Infra).
        if (known = @directory.organization(domain: URI(main).host))
          @listed = { organization_id: known.id, website: main }
          return [ :listed, nil, "Its main domain #{URI(main).host} is already listed" ]
        end
        begin
          @following_brand = true
          return verify(name, main)
        ensure
          @following_brand = false
        end
      end
      return [ :not_named, page, "The page doesn't name #{name}" ] unless names?(text, name)
      # The name, the nuclear work and the address must be the site owner's, not a
      # customer's in a testimonial (#932: Mainstream Engineering on calnanocorp.com).
      return [ :not_named, page, "The page names #{name} but isn't its own site" ] unless own_site?(page, name)
      # Or the company's own wire release states it, in its About section (#1021).
      unless nuclear_exempt?(website) || nuclear?(text, brand(name)) || release_with_quote(name)
        return [ :not_nuclear, page, "The page states no nuclear work" ]
      end
      unless @us_shown_elsewhere || us_shown?(page, name)
        return [ :not_us, page, NOT_US ]
      end

      [ :ok, page, nil ]
    end

    NOT_US = "Neither its own pages nor its own releases show a US headquarters, office or address".freeze
    # Fewer visible characters than this: a page drawn by script (#987).
    SCRIPT_SHELL = 200
    # A subdomain word that marks a copy for testing or review ("staging.", "public-stag.", "dev2.").
    STAGING_WORDS = %w[stag stage staging dev develop development test testing qa uat preview sandbox].freeze
    # Only the labels before the registered domain count ("stage.co.uk" is a company's own domain; Copilot).
    def staging_host?(url)
      subdomain = PublicSuffix.parse(URI(url).host.to_s.downcase, ignore_private: true).trd.to_s
      subdomain.split(/[.-]/).any? { |word| STAGING_WORDS.include?(word.sub(/\d+\z/, "")) }
    rescue URI::Error, PublicSuffix::Error
      false
    end

    # The page is the company's own when its name is in the page's own name for
    # itself (title, og:site_name, the first h1, the header's logo) or its address.
    def own_site?(page, name)
      doc = Nokogiri::HTML(page.content_text)
      logos = doc.css("header img[alt], nav img[alt]").select { |img| "#{img['src']} #{img['class']} #{img['id']} #{img['alt']}".match?(/logo/i) }
      marks = site_names(page) + [ doc.at_css("h1")&.text.to_s.squish ] + logos.map { |img| img["alt"].squish }
      marks.any? { |mark| names?(mark, name) } || host_names?(page.final_url.presence || page.url, name)
    end

    # The address carries the name: "sawtoothsim.com" (its first word), "ws-corp.com" (the brand), "srnl.gov" (its initials).
    NAME_FILLER = %w[of and the for].freeze
    # A first word many names share never matches an address alone (DQ on #985): "Advanced" isn't advancedenergy.com's.
    GENERIC_FIRST = %w[university college institute advanced nuclear american national international global united general
      energy power atomic atomics home about welcome].freeze
    def host_names?(url, name)
      words = brand(name).downcase.scan(/[[:alnum:]]+/)
      return false if words.empty?

      whole = words.join
      initials = (words - NAME_FILLER).map { |word| word[0] }.join
      host = PublicSuffix.parse(URI(url).host.to_s.downcase, ignore_private: true)
      labels = [ host.trd, host.sld ].compact.join(".").delete_prefix("www.").split(".").map { |label| label.delete("^a-z0-9") }
      labels.any? do |label|
        (whole.length >= 3 && label.include?(whole)) || (words.first.length >= 4 && !GENERIC_FIRST.include?(words.first) && label.start_with?(words.first)) ||
          (initials.length >= 2 && label == initials) || (initials.length >= 3 && label.start_with?(initials))
      end
    rescue URI::Error, PublicSuffix::Error
      false
    end

    # A site's home page: at its www. address when the bare one gives nothing (ansys.com and cwnuclear.com only send a
    # visitor on, in a way the Fetcher doesn't follow). Never after a block or a robots.txt refusal.
    def home_page(website)
      page = snapshot(website) and return page

      host = URI(website).host.to_s
      return if host.start_with?("www.") || PublicSuffix.parse(host, ignore_private: true).trd.present?
      return if @last_read&.crawl_blocked? || @last_read&.crawl_needs_human?

      snapshot(website.sub(host, "www.#{host}"))
    rescue URI::Error, PublicSuffix::Error
      nil
    end

    # A page as a source of this kind, read through the shared Fetcher.
    def snapshot(url)
      @last_read = nil
      return if Source.ours?(url)

      # Read as a plain web page, so Enrich (company_pages) can take it over later; only a verified copy is this kind's.
      source = Source.find_or_create_by!(url:) { |row| row.source_kind = "web_page" }
      DataQuality::Snapshot.take(source, fetcher: @fetcher)
      @last_read = source.reload
      source if source.crawl_ok? && source.content_text.present?
    end

    def propose(name, website, page, found, organization_id: nil, release: nil)
      # The verified home page, copied as this kind's own source (its URL marked): only
      # a page that passed verify is ever extracted here (Copilot). Or the company's own
      # release that gave the quote, marked with the verified site's host (#1021).
      site = page.final_url.presence || page.url
      url = release ? "#{release.url.split('#').first}#{RELEASE_MARK}#{URI(site).host}" : "#{site}#{LEAD_MARK}"
      copied = release || page
      verified = Source.find_or_initialize_by(url:)
      verified.update!(source_kind:, title: name, crawl_status: "ok", fetched_at: copied.fetched_at, http_status: copied.http_status,
        content_text: copied.content_text, content_sha256: copied.content_sha256, extracted_sha256: nil, enrich_organization_id: organization_id)
      BUSY_TRIES.times do |attempt|
        @pipeline.call(self)
        break
      rescue DataQuality::Pipeline::AlreadyRunning
        # A crawl's run holds the lock: wait, and in the end say "busy", which isn't one of the lead's tries (Infra).
        return outcome(:retry, name:, website:, reason: "Another run was busy; tried again later", found:) if attempt == BUSY_TRIES - 1

        @sleeper.call(BUSY_WAIT)
      end
      candidate = Candidate.where(source: verified, kind: "organization").order(:id).last
      return unconfirmed(name, website, "The page has no sentence naming #{name} and its nuclear work", found) unless candidate

      outcome(:proposed, name:, website:, candidate_id: candidate.id, found:)
    end
end
