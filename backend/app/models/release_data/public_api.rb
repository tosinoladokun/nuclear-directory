# What the public API (/api/v1, documented at /api) answers, from the newest dataset release held in memory: never the
# database, and nothing the release doesn't contain. It shares its lookups with the MCP tools (ReleaseData::Tools), so
# the two agree. The answers are a public contract: fields are added, never renamed or removed (the test pins them).
class ReleaseData::PublicApi
  # A question that can't be answered as asked (400), and a record the release doesn't have (404).
  class BadRequest < StandardError; end
  class NotFound < StandardError; end

  Companies, Facilities = ReleaseData::Tools::SearchCompanies, ReleaseData::Tools::ListFacilities
  DEFAULT_LIMIT = 50
  MAX_LIMIT = 100
  MAX_TEXT = 200
  PAGING = %w[limit offset].freeze
  STATE = /\A[A-Za-z]{2}\z/

  # Each list's filters and what they accept: one of a list, a pattern, or any text (nil).
  COMPANY_FILTERS = { "q" => nil, "category" => Companies::BUCKETS, "role" => Companies::ROLES, "technology" => Companies::TECHNOLOGIES,
                      "hq_state" => STATE }.freeze
  PLANT_FILTERS = { "q" => nil, "state" => STATE, "status" => Facilities::STATUSES, "facility_type" => Facilities::TYPES, "reactor_type" => nil,
                    "level" => Facilities::LEVELS }.freeze
  LINK_FILTERS = { "link_type" => ReleaseData::Tools::GetCompany::LINK_TYPES }.freeze

  # params: the query string's, as text.
  def initialize(params, release: ReleaseData.current)
    @params, @release = params, release
  end

  def companies
    given = filters(COMPANY_FILTERS)
    found = Companies.new(release).matching(query: given["q"], bucket: given["category"], **given.slice("role", "technology", "hq_state").symbolize_keys)
    list(:companies, found, Companies::FIELDS)
  end

  def plants
    given = filters(PLANT_FILTERS)
    level = given["level"] || (given["reactor_type"] ? "unit" : "site")
    found = Facilities.new(release).matching(level:, **given.slice("state", "status", "facility_type", "reactor_type").symbolize_keys)
    words = given["q"].to_s.squish.downcase
    found = found.select { |plant| plant["name"].downcase.include?(words) } if words.present?
    list(:plants, found, Facilities::FIELDS)
  end

  # Its links come 20 at a time.
  def company(slug)
    given = filters(LINK_FILTERS, paging: %w[offset])
    found!("companies", slug)
    answer = tool("get_company", slug:, link_type: given["link_type"], offset: whole("offset", 0))
    { **answer.except(:release, :credit), next_offset: answer[:next_offset], **credit }
  end

  def plant(slug)
    filters({}, paging: [])
    found!("facilities", slug)
    answer = tool("get_facility", slug:)
    { plant: answer[:facility], **answer.except(:facility, :release, :credit), **credit }
  end

  # The site's categories, with how many of the release's companies are in each.
  def categories
    filters({}, paging: [])
    counts = release.companies.values.flat_map { |company| Array(company["buckets"]) }.tally
    { categories: Category.buckets.map { |category| { key: category.key, name: category.name, companies: counts.fetch(category.key, 0) } }, **credit }
  end

  private
    attr_reader :params, :release

    def tool(name, **arguments) = ReleaseData::Tools.call(name, arguments, release:)

    def list(name, found, fields)
      limit, offset = whole("limit", DEFAULT_LIMIT, 1..MAX_LIMIT), whole("offset", 0)
      shown = found.drop(offset).first(limit)
      more = offset + shown.size
      { total: found.size, next_offset: (more if shown.any? && more < found.size), name => shown.map { |row| row.slice(*fields) }, **credit }
    end

    def credit
      { release: { version: release.version, released_on: release.released_on, doi: release.doi, url: ReleaseData::Tools::PAGE },
        credit: ReleaseData::Tools::CREDIT }
    end

    def found!(table, slug)
      return if (table == "companies" ? release.companies : release.facilities).key?(slug)

      raise NotFound, "No #{table == 'companies' ? 'company' : 'plant'} has the slug #{slug.first(80)} in this release. " \
        "Find slugs at /api/v1/#{table == 'companies' ? 'companies' : 'plants'}."
    end

    # The filters given, each checked: a mistyped one is refused, never ignored, or the answer would look right and be wrong.
    def filters(accepted, paging: PAGING)
      known = accepted.keys + paging
      unknown = params.keys - known
      raise BadRequest, "Unknown parameter #{unknown.first.first(80)}. #{known.any? ? "Use #{known.join(', ')}." : 'This address takes none.'}" if unknown.any?

      accepted.filter_map { |name, rule| [ name, checked(name, rule) ] if params.key?(name) }.to_h
    end

    def checked(name, rule)
      value = params[name]
      raise BadRequest, "Give #{name} a value of at most #{MAX_TEXT} characters." unless value.is_a?(String) && value.valid_encoding? && value.strip.present? && value.length <= MAX_TEXT

      value = value.strip
      raise BadRequest, "#{name} must be one of #{rule.join(', ')}." if rule.is_a?(Array) && rule.exclude?(value)
      raise BadRequest, "#{name} must be a two-letter state code, such as TN." if rule.is_a?(Regexp) && !value.match?(rule)

      value
    end

    def whole(name, default, range = 0..1_000_000)
      return default unless params.key?(name)

      value = params[name].to_s
      number = value.to_i if value.match?(/\A\d{1,7}\z/)
      number && range.cover?(number) ? number : raise(BadRequest, "#{name} must be a whole number from #{range.min} to #{range.max}.")
    end
end
