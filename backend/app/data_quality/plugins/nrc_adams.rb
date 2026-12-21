# NRC's document library (ADAMS), through its Public Search API: licensing
# letters, applications and pre-application documents. Each search in
# SEARCHES is run at most once a day and its documents' catalogue fields
# stored, one JSON line each.
#
# Extract (PM, 29 Oct) reads only documents on a reactor developer's docket:
# a pre-application project (999...) or a new reactor (052...). Routine
# documents about operating plants are left alone. No model is asked.
# - A company in the directory named as the document's author or addressee
#   gets the document as evidence (a company claim that matches it).
# - A name the directory doesn't have, in a company form (Inc, LLC, Co…),
#   is proposed as a new company with the document as its source (10 Nov).
# - NRC's letter assigning a project number (a developer entering NRC
#   pre-application) is one news item about that company, for a person,
#   and its licensing stage: pre-application on that docket from the
#   letter's date (#650).
#
# The API needs a subscription key (ADAMS_API_KEY, sent as NRC asks in the
# Ocp-Apim-Subscription-Key header, never stored). Without one the crawl
# does nothing. A block or a refused key is recorded on the search's source.
class DataQuality::Plugins::NrcAdams < DataQuality::Plugin
  API_URL = "https://adams-api.nrc.gov/aps/api/search"
  FIELDS = %w[AccessionNumber DocumentTitle DocumentDate DocumentType DocketNumber AuthorAffiliation AddresseeAffiliation Url].freeze
  DAYS = 14
  # Name => [query text, extra filters]; every search is limited to the last DAYS days, newest first.
  SEARCHES = {
    "pre-application" => [ "\"pre-application\"", [] ],
    "advanced reactor licensing" => [ "\"advanced reactor\" OR \"construction permit\" OR \"operating license application\"", [] ]
  }.freeze
  NO_KEY = "no ADAMS_API_KEY set"

  def initialize(fetcher: DataQuality::Fetcher.new, key: ENV["ADAMS_API_KEY"], today: -> { Date.current }, directory: DataQuality::DirectoryClient.new)
    @fetcher = fetcher
    @key = key.presence
    @today = today
    @directory = directory
  end

  def crawl(_run)
    return { "skipped" => NO_KEY } unless @key

    stats = SEARCHES.to_h do |name, (query, filters)|
      source = Source.find_or_create_by!(url: "#{API_URL}##{name.parameterize}") do |row|
        row.source_kind = INDEX_SOURCE_KIND
        row.title = "NRC ADAMS search: #{name}"
      end
      # A search stored before searches had their own kind (first read, 28 Oct).
      source.update!(source_kind: INDEX_SOURCE_KIND) unless source.source_kind == INDEX_SOURCE_KIND
      [ name, DataQuality::Snapshot.claim(source) { search(source, query, filters) }.to_s ]
    end
    stats.merge("documents" => store_documents)
  end

  # Each developer document as its own source, at its public address (the
  # PDF): what a claim cites. Its line is written once; it doesn't change.
  def store_documents
    # Documents read before this version of extract (any age, not only those
    # still in the 14-day searches) are extracted again.
    Source.where(source_kind:).where.not(extracted_sha256: nil).find_each do |source|
      source.update!(extracted_sha256: nil) if source.extracted_rows_sha256 != rows_sha256(source)
    end
    texts = Source.where(source_kind: INDEX_SOURCE_KIND).crawl_ok.pluck(:content_text)
    texts.sum do |text|
      self.class.developer_documents(text).count do |line, doc|
        url = doc["Url"].to_s
        next false unless url.start_with?("https://")

        source = Source.find_or_initialize_by(url:)
        unless source.new_record?
          # Read before this version of extract (stages, #650): extracted again.
          source.update!(extracted_sha256: nil) if source.extracted_sha256.present? && source.extracted_rows_sha256 != rows_sha256(source)
          next false
        end

        source.update!(source_kind:, title: "NRC #{doc['AccessionNumber']}: #{doc['DocumentTitle'].to_s.squish.truncate(200)}",
          content_text: line, content_sha256: Digest::SHA256.hexdigest(line), crawl_status: "ok", fetched_at: Time.current,
          published_on: (Date.iso8601(doc["DocumentDate"].to_s) rescue nil))
        true
      end
    end
  end

  INDEX_SOURCE_KIND = "nrc_adams_index"
  # What extract proposes from a document: a new version reads every document again.
  # stages-3: company names without document-title words (DQ, 11 Nov); documents read before are extracted again.
  EXTRACT_VERSION = "stages-3"
  NRC = "U.S. Nuclear Regulatory Commission"
  # A pre-application project (999...) or a new reactor's docket (052...).
  DEVELOPER_DOCKET = /\A(?:999|052)\d{5}\z/
  PROJECT_NUMBER = /assignment of project number/i
  # Project-number letters are Tosin's to approve, each (DQ, 29 Oct).
  NEWS_DAYS = 60
  NEWS_PER_READ = 5
  # A lead is a company by its own form (DQ): never a person or a placeholder.
  COMPANY_FORM = /\b(?:Inc|LLC|L\.L\.C|Corp|Corporation|Co|Company|Ltd|Limited|PLC|plc|GmbH|S\.A|AG|LP|L\.P|Group|Holdings)\b\.?/

  # One document's source: its developer's evidence, or its news.
  def extract(source, _run)
    since = (@today.call - NEWS_DAYS).iso8601
    news = 0
    taken = decided_urls
    self.class.developer_documents(source.content_text).flat_map do |line, doc|
      names = self.class.organizations(doc)
      known = names.select { |name| @directory.organization(name:) }
      # A developer the directory doesn't have, named in a company form on its
      # own docket: a new company for a person to create (Tosin, 10 Nov), the
      # NRC document as its source. Other names are never proposed.
      fresh = names.reject { |name| known.include?(name) }.select { |name| self.class.lead_name?(name) }
      claims = (known + fresh).map { |name| { kind: "organization", payload: { "name" => name } } }
      if doc["DocumentTitle"].to_s.match?(PROJECT_NUMBER) && known.any?
        # The letter opens the developer's pre-application project: its stage, from that date (#650).
        claims.concat(project_stages(doc, known))
        if doc["DocumentDate"].to_s >= since && news < NEWS_PER_READ && !taken.include?(doc["Url"])
          news += 1
          claims << project_news(doc, known)
        end
      end
      claims.map { |claim| claim.merge(quote: line) }
    end
  end

  # A name worth a lead: a company by its own form, from a document's header (DQ, 29 Oct), and ending with it:
  # "State of VA, Corporation Commission, Division of ..." is an office (#1080).
  def self.lead_name?(name) = name.delete_suffix(".").match?(CLOSING_FORM)

  # [[stored line, document]] for documents on a developer's docket: a
  # pre-application project, or a new reactor's that isn't an operating
  # plant in the directory (Vogtle 3 and 4 kept their 052 dockets).
  def self.developer_documents(text)
    text.to_s.lines(chomp: true).filter_map do |line|
      doc = JSON.parse(line)
      next unless doc.is_a?(Hash)

      [ line, doc ] if Array(doc["DocketNumber"]).any? { |docket| developer_docket?(docket.to_s) }
    rescue JSON::ParserError
      nil
    end
  end

  def self.developer_docket?(docket)
    return false unless docket.match?(DEVELOPER_DOCKET)
    return true if docket.start_with?("999")

    DataQuality::DirectoryClient.new.facility(nrc_docket: docket)&.status != "operating"
  end

  # The company a title opens with ("Leapfrog Nuclear Co. - Assignment of
  # ..."), first, when it's in a company form; then the document's authors
  # and addressees other than NRC's own offices (DQ, 29 Oct).
  def self.organizations(doc)
    titled = company_in(doc["DocumentTitle"].to_s.split(/\s+-\s+/, 2).first)
    # A title naming the company wins over the addressee's affiliation (DQ, 10 Nov: "The Leapfrog Group" isn't Leapfrog Nuclear Co).
    addressees = titled ? [] : Array(doc["AddresseeAffiliation"])
    ([ titled ] + Array(doc["AuthorAffiliation"]) + addressees).map { |name| name.to_s.squish }
      .reject { |name| name.empty? || name.start_with?("NRC") || name.casecmp?(NRC) }.uniq
  end

  # The words of a document's own name, never part of a company's.
  DOCUMENT_WORDS = /\b(?:report|summary|audit|letter|assignment|project number|topical|plan|application|submittal|request|review|meeting|response|acceptance|approval|notice|safety evaluation|agreement)\b/i
  # A company form closing a name, a parenthetical at most after it (#1080).
  CLOSING_FORM = /#{COMPANY_FORM.source}(?:\s*\([^)]*\))?\z/

  # The company a title's head names: after its last "of/for/from/by/regarding",
  # without leading document-name parts ("Summary Report on the Regulatory
  # Audit of Topical Report, Oklo, Inc" is "Oklo, Inc"; DQ, 11 Nov). Only a
  # head that ends as a company's name does: "Ltr to Virginia State Corporation
  # Commission" and a public comment's title aren't one (#1080).
  def self.company_in(head)
    name = head.to_s.squish.delete_suffix(".").split(/\s+(?:of|for|from|by|regarding|re:?)\s+(?:the\s+)?/i).last.to_s
    parts = name.split(/,\s*/)
    parts.shift while parts.size > 1 && parts.first.match?(DOCUMENT_WORDS)
    name = parts.join(", ")
    # A form alone ("Inc", left when the rest was document-name parts) names no one.
    name if name.match?(CLOSING_FORM) && name.sub(COMPANY_FORM, "").match?(/\p{L}/) && !name.match?(DOCUMENT_WORDS)
  end

  def rows_sha256(source) = (Digest::SHA256.hexdigest("#{EXTRACT_VERSION}\n#{source.content_text}") if source.content_text.present?)

  def quote_in_source?(source, quote) = quote.present? && source.content_text.to_s.lines(chomp: true).include?(quote.to_s)

  def verification_context(_source, quote) = quote

  def source_facts(_source)
    "This is a list of documents from the U.S. Nuclear Regulatory Commission's document library (ADAMS), one per " \
      "line: accession number, title, date, document type, NRC docket numbers, and the organizations that wrote it " \
      "(AuthorAffiliation) and received it (AddresseeAffiliation). A docket starting 999 is a reactor developer's " \
      "pre-application project; one starting 052 is a new reactor's."
  end

  def max_dropped_share(_source) = 0.0

  private
    # News items a person or match already has: an announcement isn't proposed twice.
    def decided_urls
      Candidate.joins(:source).where(sources: { source_kind: }, kind: "news_item").where.not(status: "new")
        .pluck(Arel.sql("candidates.payload->>'url'")).compact.to_set
    end

    def project_stages(doc, known)
      date = (Date.iso8601(doc["DocumentDate"].to_s).iso8601 rescue nil) or return []
      dockets = Array(doc["DocketNumber"]).map(&:to_s).select { |docket| docket.start_with?("999") }
      known.product(dockets).map do |name, docket|
        { kind: "licensing_stage", payload: { "organization" => { "name" => name }, "stage" => "pre_application", "nrc_docket" => docket,
          "effective_on" => date } }
      end
    end

    def project_news(doc, known)
      { kind: "news_item", payload: {
        "url" => doc["Url"], "title" => doc["DocumentTitle"].to_s.squish, "publisher" => NRC, "published_on" => doc["DocumentDate"],
        "summary" => "NRC assigned a pre-application project number (docket #{Array(doc['DocketNumber']).join(', ')}).",
        "about" => [ { "name" => NRC, "type" => "organization" }, *known.map { |name| { "name" => name, "type" => "organization" } } ] }.compact }
    end

    def search(source, query, filters)
      return :skipped_recent if source.fetched_at&.to_date == Date.current

      since = (@today.call - DAYS).iso8601
      body = { "q" => query, "filters" => [ *filters, { "field" => "DocumentDate", "value" => "(DocumentDate ge '#{since}')" } ],
        "anyFilters" => [], "legacyLibFilter" => false, "mainLibFilter" => true, "sort" => "DocumentDate", "sortDirection" => 1, "skip" => 0 }
      response = @fetcher.post_json(API_URL, body, headers: { "Ocp-Apim-Subscription-Key" => @key })
      attempt = { fetched_at: Time.current, http_status: response.status }
      return failed(source, attempt, response) unless response.kind == :ok

      text = lines(response.body)
      sha = Digest::SHA256.hexdigest(text)
      changed = sha != source.content_sha256
      source.update!(attempt.merge(crawl_status: "ok", status_reason: nil, blocked_streak: 0)
        .merge(changed ? { content_text: text, content_sha256: sha } : {}))
      changed ? :changed : :unchanged
    rescue JSON::ParserError
      source.update!(fetched_at: Time.current, crawl_status: "needs_human", status_reason: "ADAMS answered with something that isn't JSON")
      :needs_human
    end

    # As Snapshot records a failure: robots' refusal needs a person at once,
    # a block after BLOCKED_STREAK_LIMIT in a row; anything else is retried.
    def failed(source, attempt, response)
      attempt = attempt.merge(status_reason: response.reason)
      case response.kind
      when :blocked
        streak = source.blocked_streak + 1
        source.update!(attempt.merge(blocked_streak: streak,
          crawl_status: streak >= DataQuality::Snapshot::BLOCKED_STREAK_LIMIT ? "needs_human" : "blocked"))
      when :disallowed
        source.update!(attempt.merge(crawl_status: "needs_human"))
      else
        source.update!(attempt)
      end
      response.kind
    end

    # The documents' catalogue fields, one JSON line each; never their text.
    def lines(body)
      json = JSON.parse(body)
      documents = json.is_a?(Array) ? json : Array(json["results"] || json["documents"] || json["value"] || json["data"])
      rows = documents.map { |each| each.is_a?(Hash) && each["document"].is_a?(Hash) ? each["document"] : each }.grep(Hash)
      return "No documents in the answer; keys: #{json.is_a?(Hash) ? json.keys.join(', ') : json.class}" if rows.empty?

      # A document with none of the expected fields keeps its field names, so the reader can be adapted.
      rows.map { |row| (row.slice(*FIELDS).presence || { "unexpected_fields" => row.keys }).to_json }.join("\n")
    end
end
