# Nuclear suppliers the NRC has inspected, for Components and manufacturing
# (and some service companies): the closest thing to an official register of
# US nuclear suppliers. The NRC lists its vendor quality assurance
# inspections on one page a year, linked from an index page.
#
# Crawl fetches the index (never extracted) and each year's page it links
# from FIRST_YEAR on, through the shared Fetcher: the newest RECENT_YEARS at
# most once a day, older ones every REFRESH_DAYS, since they hardly change. A
# block stops the crawl. A page with no inspection it can read goes to a person.
#
# Extract reads the rows of finished inspections (a report date, not "TBD") that
# are quality assurance inspections ("limited scope inspection"). Each opens
# with the company and the place inspected: "Henry Pratt Company, Kimball, TN,
# limited scope inspection to assess …". For a US place it proposes the
# company, quoting that sentence, and the components category only when the
# sentence says the company fabricates or manufactures equipment. The place is
# the facility inspected, not a headquarters, so it's never proposed as one.
# A division is named by its company (DATA.md: one company per brand):
# "Curtiss-Wright, QualTech NP" is Curtiss-Wright. A company the directory
# already has isn't proposed again, a rejected one included. No model is
# asked. Match, verify and a person's approval are shared.
class DataQuality::Plugins::NrcVendorInspections < DataQuality::Plugin
  INDEX_URL = "https://www.nrc.gov/licensing-applications/new-reactor-licensing/how-we-regulate/regulatory-oversight/" \
    "quality-assurance-for-new-reactors/vendor-qa-inspections/inspection-reports".freeze
  INDEX_SOURCE_KIND = "nrc_vendor_inspections_index"
  YEAR_PATH = %r{/vendor-qa-inspections/inspection-reports/(20\d\d)/?\z}
  # Older lists name many companies since sold or renamed (AREVA, CB&I, WECTEC).
  FIRST_YEAR = 2018
  RECENT_YEARS = 2
  REFRESH_DAYS = 30
  # A company inspected longer ago than this may have been sold or renamed: its claim says so (Data Quality).
  CHECK_NAME_AFTER = 3
  NO_YEARS = "The NRC's vendor inspection index links no yearly pages; the page layout may have changed"
  NO_ROWS = "Couldn't find any vendor inspections on this page; the page layout may have changed"
  ROLE = "components"

  REPORT_DATE = %r{\d{1,2}/\d{1,2}/\d{2,4}}
  # "<company>, <place>, limited scope inspection"
  HEAD = /\A(?<head>.+?)\s*,?\s+limited[ -]scope\s+inspection\b/i
  # The description's first sentence; "U.S." and "Inc." followed by a small letter don't end it.
  SENTENCE = /\A.+?limited[ -]scope\s+inspection\b.*?(?:(?<!\bU\.S)\.(?=\s+[A-Z]|\s*\z)|\z)/i
  LEGAL = /\A(?:Inc|Incorporated|LLC|L\.L\.C|Corp|Corporation|Co|Company|Ltd|Limited|LP|L\.P)\.?\z/i
  # Making equipment, as the row says it: a verb of making and what's made. Never "manufactured": parts a
  # dedication or testing firm handles were often manufactured by others (Data Quality, 28 Dec 2026).
  MAKES = /\b(?:fabricat(?:ion|ing|es?)|manufactur(?:ing|es?))\b/i
  EQUIPMENT = /\b(?:components?|valves?|pumps?|motors?|breakers?|switchgear|cables?|cylinders?|detectors?|instrumentation|batter(?:y|ies)|equipment|parts)\b(?!\s+21)/i
  # "Ontario, CA" on this list is Canada, though California has an Ontario too: left out, never guessed.
  PROVINCES = %w[Ontario Quebec Alberta Manitoba Saskatchewan].freeze
  STATES = LinkCard::US_STATES.invert.merge(LinkCard::US_STATES.keys.to_h { |code| [ code, code ] }).freeze

  Row = Data.define(:name, :quote) do
    def makes_equipment? = quote.match?(MAKES) && quote.match?(EQUIPMENT)
  end

  # The stored page has no inspections to extract from.
  class RowsMissing < StandardError; end

  def initialize(fetcher: DataQuality::Fetcher.new, directory: DataQuality::DirectoryClient.new)
    @fetcher = fetcher
    @directory = directory
  end

  def crawl(_run)
    index = Source.find_or_create_by!(url: INDEX_URL) do |source|
      source.source_kind = INDEX_SOURCE_KIND
      source.title = "NRC: vendor quality assurance inspection reports"
    end
    stats = { "index" => DataQuality::Snapshot.take(index, fetcher: @fetcher).to_s }
    return stats.merge("stopped" => "index blocked") if stats["index"] == "blocked" || index.blocked_streak.positive?
    return stats if index.content_text.blank?

    years = year_urls(index.content_text)
    if years.empty?
      index.update!(crawl_status: "needs_human", status_reason: NO_YEARS)
      return { "index" => "needs_human" }
    end

    pages = Hash.new(0)
    years.sort.reverse.each_with_index do |(year, url), position|
      page = year_page(year, url)
      next pages["not_due"] += 1 if position >= RECENT_YEARS && settled?(page)

      result = DataQuality::Snapshot.take(page, fetcher: @fetcher).to_s
      if page.crawl_ok? && page.content_text.present? && descriptions(page.content_text).empty?
        page.update!(crawl_status: "needs_human", status_reason: NO_ROWS)
        result = "needs_human"
      end
      pages[result] += 1
      return stats.merge("pages" => pages, "stopped" => "#{year} page blocked") if result == "blocked" || page.blocked_streak.positive?
    end
    stats.merge("pages" => pages)
  end

  def extract(source, _run)
    raise RowsMissing, "#{NO_ROWS} (#{source.url})" if descriptions(source.content_text).empty?

    # A company this page proposed before is proposed again, so the dropped check still counts it as listed.
    ours = Candidate.where(source:, kind: "organization").pluck(Arel.sql("payload->>'name'")).to_set
    rows(source.content_text).group_by { |row| @directory.normalize_organization_name(row.name) }.values.flat_map do |same|
      # The first row that says what it makes, else the newest.
      row = same.find(&:makes_equipment?) || same.first
      name = same.first.name
      next [] if !ours.include?(name) && listed?(name)

      candidates(name, row, note: old_name_note(source))
    end
  end

  # One year's page a night, newest first: about ten new companies for Data Quality to read.
  def new_sources_per_run = 1
  def new_source_order(sources) = sources.sort_by { |source| -source.url[YEAR_PATH, 1].to_i }

  # The inspections only: the page around them changes on its own.
  def rows_sha256(source)
    text = rows(source.content_text).map(&:quote).join("\n")
    Digest::SHA256.hexdigest(text) if text.present?
  end

  def quote_in_source?(source, quote)
    quote.present? && descriptions(source.content_text).any? { |description| description.start_with?(quote.squish) }
  end

  def verification_context(_source, quote) = quote

  def source_facts(source)
    return unless source.source_kind == source_kind

    "This is the U.S. Nuclear Regulatory Commission's list of its quality assurance inspections of vendors: companies that " \
      "supply parts or services to NRC-regulated nuclear facilities. Each row names the company inspected, then the place " \
      "inspected (not necessarily its headquarters), then what the inspection covered. A row that says the inspection " \
      "covered fabricating or manufacturing equipment (its scope) states that the company makes that equipment for nuclear " \
      "facilities: the NRC inspects what a vendor does there. That makes it a nuclear equipment manufacturer. " \
      "An inspection is not an NRC endorsement."
  end

  private
    # { 2026 => url }, the first link to each year (the page links every year twice, at two addresses).
    def year_urls(html)
      Nokogiri::HTML(html.to_s).css("a[href]").each_with_object({}) do |link, found|
        url = URI.join(INDEX_URL, link["href"].to_s.strip).to_s
        year = url[YEAR_PATH, 1].to_i
        found[year] ||= url if year >= FIRST_YEAR && URI(url).host == "www.nrc.gov"
      rescue URI::Error
        next
      end
    end

    # A year keeps the page it was first read at, so a changed link order never makes a second one.
    def year_page(year, url)
      Source.where(source_kind:).order(:id).find { |source| source.url[YEAR_PATH, 1].to_i == year } ||
        Source.find_or_create_by!(url:) { |source| source.source_kind = source_kind; source.title = "NRC: #{year} vendor inspection reports" }
          .tap { |source| source.update!(source_kind:) if source.source_kind == "web_page" }
    end

    def settled?(page) = page.crawl_ok? && page.content_text.present? && page.fetched_at&.after?(REFRESH_DAYS.days.ago)

    # The Description of every finished inspection: a table row whose first cell has a report date.
    def descriptions(html)
      @descriptions ||= {}
      @descriptions[html.hash] ||= Nokogiri::HTML(html.to_s).css("table tr").filter_map do |row|
        cells = row.xpath("./td|./th").map { |cell| cell.xpath(".//text()").map(&:text).join(" ").squish }
        cells[1] if cells.size >= 2 && cells[0].match?(REPORT_DATE) && cells[1].match?(HEAD)
      end
    end

    def rows(html)
      descriptions(html).filter_map do |description|
        parts = description[HEAD, :head].split(/\s*,\s*/)
        next if parts.size < 3

        *named, city, state = parts
        next unless STATES[state.delete_suffix(".")] && PROVINCES.exclude?(city)

        name = company(named) or next
        Row.new(name:, quote: description[SENTENCE])
      end
    end

    # The company, without its division, unit or the initials after it:
    # ["Curtiss-Wright", "QualTech NP"], ["Mirion Technologies (IST) Corporation"], ["AZZ Nuclear | NLI"].
    def company(named)
      legal = named.drop(1).take_while { |part| part.sub(/\s*\([^)]*\)\z/, "").match?(LEGAL) }
      first = named.first.split(/\s+[–—-]\s+|\s*\|\s*/).first.to_s
      [ first, *legal ].join(", ").sub(/\s*\([A-Z][A-Za-z&-]*\)\z/, "").squish.presence
    end

    def listed?(name) = @directory.organization(name:).present? || @directory.same_brand_organizations(name).any?

    def old_name_note(source)
      year = source.url[YEAR_PATH, 1].to_i
      "Inspected in #{year}: check it still trades under this name" if year < Date.current.year - CHECK_NAME_AFTER
    end

    def candidates(name, row, note: nil)
      company = { kind: "organization", quote: row.quote, payload: { "name" => name }, notes: note }.compact
      return [ company ] unless row.makes_equipment?

      [ company, { kind: "organization_role", quote: row.quote, payload: { "organization" => { "name" => name }, "role" => ROLE } } ]
    end
end
