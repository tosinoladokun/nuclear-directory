# Instant search's index (#696): every published company and plant site,
# compact, for the browser to filter as people type and draw the same rows
# as today's instant results. Only what the public pages show, plus public
# identifiers to search by: NRC dockets and EIA plant IDs (both in the open
# dataset) and stock tickers. Shape agreed
# with Site (31 Oct):
#
#   { "v" => version,
#     "icons" => { key => "<svg ...>" },   # only the icons in use
#     "items" => [ { "k" => "c" or "p", "s" => slug, "n" => name, "sn" => short name, "a" => [ other names ],
#                    "d" => short description, "m" => "Reactor designer · Seattle, WA", "i" => icon key,
#                    "b" => "nd-bucket--fuel", "c" => connection count,
#                    "x" => [ IDs people search by: ticker; NRC dockets and EIA plant ID of a site and its units ],
#                    "u" => [ [ unit slug, name, other names and docket... ] ],   # the units its page lists (#136)
#                    "o" => how many of "a", from the first, are the plant's own names, not its units' (with "u" only) } ],
#     "tags" => [ { "s" => tag key, "n" => "Small modular reactors", "a" => [ "smr", "small modular" ],
#                   "c" => company count, "i" => icon key } ] }   # a topic page: /companies?tag=key
#
# Companies, then plant sites, each Most connected first. Empty keys are left out.
class SearchIndex
  # Changes whenever anything the index shows may have changed: a row
  # updated, added or deleted (the count) in any table it reads.
  FORMAT = "units-v3"

  def self.version
    stamps = [ Organization, Facility, OrganizationAlias, FacilityAlias, OrganizationRole, OrganizationTechnology, Relationship, FacilityRelationship,
               DealTerm, Role ].map { |model| model.pick(Arel.sql("MAX(updated_at)"), Arel.sql("COUNT(*)")).then { |at, count| "#{at&.utc&.iso8601(6)}/#{count}" } }
    # Evidence has no updated_at: which facts have it (sourced or not) is its rows and their subjects.
    stamps << Evidence.pick(Arel.sql("MAX(id)"), Arel.sql("COUNT(*)"), Arel.sql("SUM(subject_id)"), Arel.sql("SUM(hashtext(subject_type))")).join("/")
    # A link's start and end dates are read against today.
    stamps << Date.current.iso8601
    # The payload's format: bump it when what a row says changes without the data (the HQ rule of 5 Nov, #733), so the cached JSON
    # and the browser's ETag don't outlive the change.
    stamps << FORMAT
    Digest::SHA256.hexdigest(stamps.join("|")).first(16)
  end

  def initialize(helpers: ApplicationController.helpers) = @h = helpers

  def as_json(*)
    @icons = {}
    items = companies + plants
    { "v" => self.class.version, "icons" => @icons, "items" => items, "tags" => topics }
  end

  private

  attr_reader :h

  def companies
    list = DirectoryListing.new.companies.to_a
    ids = list.map(&:id)
    aliases = other_names(OrganizationAlias.where(organization_id: ids).pluck(:organization_id, :alias), list)
    roles = OrganizationRole.published.where(organization_id: ids).includes(:role).group_by(&:organization_id)
    categories = Bucket.firsts(list)
    # The middle line the list rows show: a written one only once the company has its own source.
    lines = ShortDescription.for(list)
    list.map do |company|
      role = roles[company.id]&.map(&:role)&.find { |r| r.parent_id.nil? } || roles[company.id]&.first&.role
      category = categories[company.id]
      # As company_square draws it: the category's icon, else a building.
      key = if category
        icon_key("nd-#{category.plants ? 'site-plant' : "bucket-#{category.key}"}-16") { h.bucket_icon(category) }
      else
        icon_key("buildings-16") { h.icon("buildings") }
      end
      compact("k" => "c", "s" => company.slug, "n" => company.name, "sn" => company.short_name, "a" => aliases[company.id],
        "d" => lines[company.id], "i" => key, "b" => (h.bucket_class(category) if category),
        "m" => [ (h.role_label(role) if role), h.company_place(company) ].compact.join(" · ").presence,
        "c" => company.try(:connections_count).to_i, "x" => [ company.ticker ].compact.presence)
    end
  end

  # Words people type for a topic besides its name (Tosin, 31 Oct: "HALEU", "SMR").
  TOPIC_WORDS = {
    "smr" => [ "smr", "smrs", "small modular" ],
    "microreactor" => [ "micro reactor", "micro reactors", "micro modular" ], "uranium" => [ "mining", "milling", "uranium mining" ],
    "enrichment" => [ "haleu", "leu", "enriched uranium" ], "fuel-fabrication" => [ "fuel", "triso", "fabrication" ],
    "fuel-recycling" => [ "recycling", "reprocessing", "used fuel", "spent fuel" ],
    "isotopes" => [ "medical isotopes", "radioisotopes" ], "national-labs" => [ "national lab", "doe lab" ],
    "venture-capital" => [ "vc", "investors" ], "data-center-buyers" => [ "data centers", "hyperscalers" ]
  }.freeze

  # The topic pages that list someone (PublicPages#tags), with their words, count and icon.
  def topics
    PublicPages.new.tags.map do |tag|
      icon, bucket = h.tag_square(tag, size: 16)
      compact("s" => tag.key, "n" => tag.name, "a" => TOPIC_WORDS[tag.key], "c" => Organization.published.where(id: tag.organization_ids).count,
        "i" => (icon_key("tag-#{tag.key}-16") { icon } if icon), "b" => (h.bucket_class(bucket) if bucket))
    end
  end

  def plants
    list = DirectoryListing.new(category: "plants").plants.to_a
    aliases = other_names(FacilityAlias.where(facility_id: list.map(&:id)).pluck(:facility_id, :alias), list)
    units = Facility.published.where(parent_id: list.map(&:id)).order(:name).pluck(:id, :parent_id, :name, :nrc_docket, :slug)
    # A published unit's name and aliases find its site ("VEGP-3" finds Plant Vogtle), as the instant search does.
    unit_aliases = FacilityAlias.where(facility_id: units.map(&:first)).pluck(:facility_id, :alias).group_by(&:first)
    unit_names = units.group_by(&:second).transform_values { |rows| rows.flat_map { |id, _, name| [ name, *unit_aliases[id]&.map(&:last) ] } }
    # Each unit's own words with its slug, so a search for one unit opens the page at its row. Only units with a source: the page lists no others.
    sourced = Evidence.where(subject_type: "Facility", subject_id: units.map(&:first)).distinct.pluck(:subject_id).to_set
    unit_words = units.select { |id, *| sourced.include?(id) }.group_by(&:second)
      .transform_values { |rows| rows.map { |id, _, name, docket, slug| [ slug, name, *unit_aliases[id]&.map(&:last), docket ].compact_blank } }
    units = units.group_by(&:second).transform_values { |rows| rows.map(&:fourth) }
    list.map do |plant|
      shown = plant.verified?
      sourced = shown && plant.try(:site_sourced)
      name = h.site_icon_name((plant.facility_type if sourced), reactor_types: [ (plant.reactor_type if sourced), *plant.try(:units_reactor_types) ],
        status: (plant.status if sourced))
      compact("k" => "p", "s" => plant.slug, "n" => plant.name, "a" => [ *aliases[plant.id], *unit_names[plant.id] ].compact_blank.uniq(&:downcase).reject { |name| name.casecmp?(plant.name) }.presence,
        "i" => icon_key("nd-#{name}-20") { h.icon(name, set: :nd, size: 20) },
        "m" => ([ h.facility_type_label(plant.facility_type), h.location(plant.city, plant.state) ].compact.join(" · ").presence if shown),
        "c" => plant.try(:connections_count).to_i,
        "x" => [ plant.nrc_docket, plant.eia_plant_id, *units[plant.id] ].compact_blank.uniq.presence, "u" => unit_words[plant.id],
        "o" => (aliases[plant.id].to_a.size if unit_words[plant.id]))
    end
  end

  def icon_key(key)
    @icons[key] ||= yield.to_s
    key
  end

  # Other names only: not the record's own name again, each once.
  def other_names(pairs, records)
    names = records.to_h { |record| [ record.id, record.name.to_s.downcase ] }
    pairs.group_by(&:first).transform_values do |rows|
      rows.map(&:last).compact_blank.uniq(&:downcase).reject { |name| name.downcase == names[rows.first.first] }.presence
    end
  end

  def compact(hash) = hash.compact
end
