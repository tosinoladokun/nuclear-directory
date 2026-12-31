class ReleaseData::Tools::SearchCompanies < ReleaseData::Tools::Base
  NAME = "search_companies".freeze
  TITLE = "Search companies".freeze
  DESCRIPTION = "Find US nuclear supply chain companies, national labs, universities and agencies by name, industry group, category, " \
    "technology or headquarters state. Give at least one input; they narrow together. Use get_company with a returned slug for its links and sources.".freeze
  DEFAULT_LIMIT = 20
  MAX_LIMIT = 50
  BUCKETS = %w[reactor-developers fuel components waste-decommissioning utilities power-buyers services investors government-research].freeze
  ROLES = %w[components conversion coolant data_center_offtaker enrichment fabrication fuel fuel_recycling government_agency heavy_water helium isotopes lead mining
    molten_salt national_lab operator project_developer reactor_services reactor_vendor regulatory_consultant research_organization sodium university
    utility venture_capital waste_decommissioning water].freeze
  TECHNOLOGIES = %w[fission fusion microreactor smr].freeze
  FIELDS = %w[slug name description hq_city hq_state buckets roles technologies status url].freeze
  INPUTS = %i[query bucket role technology hq_state].freeze

  def self.schema
    input_schema({
      query: STRING.merge(description: "Part of a name, legal name or other name, e.g. \"TerraPower\"."),
      bucket: one_of(BUCKETS, "Industry group."),
      role: one_of(ROLES, "Category a source states, e.g. enrichment or reactor_vendor."),
      technology: one_of(TECHNOLOGIES, "Technology the company works on."),
      hq_state: { type: "string", pattern: "^[A-Za-z]{2}$", description: "Headquarters state, two-letter USPS code, e.g. TN." },
      limit: limit_schema(DEFAULT_LIMIT, MAX_LIMIT)
    })
  end

  def call(query: nil, bucket: nil, role: nil, technology: nil, hq_state: nil, limit: nil)
    raise ReleaseData::Tools::Refused, "Give at least one of #{INPUTS.join(', ')}." unless [ query.to_s.squish, bucket, role, technology, hq_state ].any?(&:present?)

    found = matching(query:, bucket:, role:, technology:, hq_state:)
    { total: found.size, companies: found.first(capped(limit, default: DEFAULT_LIMIT, max: MAX_LIMIT)).map { |company| company.slice(*FIELDS) } }
  end

  # Every company that fits, in order; the public API (ReleaseData::PublicApi) pages through them.
  def matching(query: nil, bucket: nil, role: nil, technology: nil, hq_state: nil)
    words = query.to_s.squish.downcase.presence
    found = release.companies.values.select do |company|
      (words.nil? || names(company).any? { |name| name.include?(words) }) &&
        (bucket.blank? || Array(company["buckets"]).include?(bucket)) &&
        (role.blank? || Array(company["roles"]).include?(role)) &&
        (technology.blank? || Array(company["technologies"]).include?(technology)) &&
        (hq_state.blank? || company["hq_state"] == hq_state.upcase)
    end
    # A name that is or starts with the words comes first.
    found.sort_by { |company| [ words && names(company).any? { |name| name.start_with?(words) } ? 0 : 1, company["name"].downcase ] }
  end

  private
    def names(company) = [ company["name"], company["legal_name"], *company["aliases"] ].compact.map(&:downcase)
end
