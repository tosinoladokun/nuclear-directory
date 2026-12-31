class ReleaseData::Tools::ListFacilities < ReleaseData::Tools::Base
  NAME = "list_facilities".freeze
  TITLE = "List plants and reactors".freeze
  DESCRIPTION = "US nuclear plants, reactors and fuel cycle sites. A site is a place; a unit is one reactor, or at a few fuel sites one plant, under a site. level is site unless " \
    "you give reactor_type, which is stated on units. capacity_mw is net summer MW from EIA-860M; a site's is the total of its operating units. " \
    "Use get_facility with a returned slug for its owners, operator and sources.".freeze
  DEFAULT_LIMIT = 25
  MAX_LIMIT = 100
  STATUSES = %w[operating not_operating under_construction planned shut_down decommissioning].freeze
  TYPES = %w[power_reactor research_reactor fuel_facility enrichment fusion_facility uranium_mine mill other].freeze
  LEVELS = %w[site unit].freeze
  FIELDS = %w[slug name level site_slug facility_type status technology reactor_type capacity_mw city state url].freeze

  def self.schema
    input_schema({
      state: { type: "string", pattern: "^[A-Za-z]{2}$", description: "Two-letter USPS code, e.g. IL." },
      status: one_of(STATUSES, "Operating status. Some records state none."),
      facility_type: one_of(TYPES, "Kind of facility. For fusion plants use fusion_facility."),
      reactor_type: STRING.merge(description: "Reactor design type, e.g. PWR or BWR."),
      level: one_of(LEVELS, "site (default) or unit (default when reactor_type is given)."),
      limit: limit_schema(DEFAULT_LIMIT, MAX_LIMIT)
    })
  end

  def call(state: nil, status: nil, facility_type: nil, reactor_type: nil, level: nil, limit: nil)
    level = level.presence || (reactor_type.present? ? "unit" : "site")
    found = matching(state:, status:, facility_type:, reactor_type:, level:)
    { level:, total: found.size, facilities: found.first(capped(limit, default: DEFAULT_LIMIT, max: MAX_LIMIT)).map { |facility| facility.slice(*FIELDS) } }
  end

  # Every facility that fits, in order; the public API (ReleaseData::PublicApi) pages through them.
  def matching(level:, state: nil, status: nil, facility_type: nil, reactor_type: nil)
    release.facilities.values.select do |facility|
      facility["level"] == level &&
        (state.blank? || facility["state"] == state.upcase) &&
        (status.blank? || facility["status"] == status) &&
        (facility_type.blank? || facility["facility_type"] == facility_type) &&
        (reactor_type.blank? || facility["reactor_type"].to_s.casecmp?(reactor_type.strip))
    end.sort_by { |facility| [ facility["state"].to_s, facility["name"].downcase ] }
  end
end
