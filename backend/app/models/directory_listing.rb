# What the directory and search results page lists (#40). Browsing and
# searching are the same thing here: a category, a query and the filters all
# narrow one list. Only published records are listed, and connection counts
# only count published links: a fact is published when it's verified and the
# company or plant it hangs on is published too (see each model's .published),
# so unpublishing a company or plant hides everything that hangs on it.
#
#   listing = DirectoryListing.new(category: "fuel", q: "enrich", state: "TN")
#   listing = DirectoryListing.new(tag: "fusion")  # a tag's list page (#281)
#   listing.companies  # => Organizations, each with #connections_count
#   listing.plants     # => Facilities (sites, not units)
class DirectoryListing
  # Most connected is the default on every list (Tosin, 28 Oct, reversing 26 Oct); A to Z is ?sort=name.
  SORTS = { "connections" => "Most connected", "name" => "A to Z" }.freeze
  DEFAULT_SORT = "connections"

  # The Plants and sites list has its own sorts, status chips and filters (#614): largest first by default.
  PLANT_SORTS = { "capacity" => "Largest first", "name" => "A to Z" }.freeze
  DEFAULT_PLANT_SORT = "capacity"
  # The chips under the heading, in order, each with the statuses it counts. Shut down includes a site being decommissioned.
  STATUS_CHIPS = {
    "operating" => %w[operating], "under_construction" => %w[under_construction], "planned" => %w[planned],
    "restart_under_review" => %w[restart_under_review], "shut_down" => %w[shut_down decommissioning]
  }.freeze

  attr_reader :category, :tag, :query, :technology, :state, :sort, :role, :status, :type, :reactor

  # Every parameter the list reads: the controller permits these, and the page cache key is built from the same
  # list (the plants list's status, type and reactor were once left out, and one cached page answered every variant).
  FILTERS = %i[category tag q technology state sort role status type reactor].freeze

  # Every filter the list accepted but the search (a search is never cached), in FILTERS order: the page cache key.
  def cache_key_parts
    (FILTERS - %i[q]).map do |name|
      value = public_send(name)
      value.respond_to?(:key) ? value.key : value
    end
  end

  # Close names (#431): used only when an exact search finds nothing, so it
  # fills an empty result and never adds extras to a real one.
  FUZZY_THRESHOLD = 0.45
  FUZZY_LIMIT = 10
  FUZZY_MINIMUM_LENGTH = 3

  # Unknown values are ignored rather than raising: these come from the URL.
  def initialize(category: nil, tag: nil, q: nil, technology: nil, state: nil, sort: nil, role: nil, status: nil, type: nil, reactor: nil, fuzzy: false)
    @args = { category:, tag:, q:, technology:, state:, sort:, role:, status:, type:, reactor: }
    @fuzzy = fuzzy
    @category = Category.find(category)
    # A tag narrows companies, so it's ignored on Plants and sites.
    @tag = Tag.find(tag) unless @category&.plants
    @query = q.to_s.strip.first(100).presence
    # A filter value that isn't one of the options is dropped, so a stale or
    # mistyped URL can't silently narrow the list behind an "Any" control.
    # The plants list has no Technology control (it filters by type and reactor), so a stale technology in the URL is ignored.
    @technology = technology.to_s.presence&.presence_in(technology_options.map(&:last)) unless plants_list?
    @state = state.to_s.strip.upcase.presence&.presence_in(state_options)
    @sort = sorts.key?(sort.to_s) ? sort.to_s : default_sort
    # Status, type and reactor filter the plants list only; a value that isn't an option is dropped.
    if plants_list?
      @status = status.to_s.presence&.presence_in(STATUS_CHIPS.keys)
      @type = type.to_s.presence&.presence_in(type_options.map(&:last))
      @reactor = reactor.to_s.presence&.presence_in(reactor_options.map(&:last))
    end
    # A bucket made of several roles narrows to one of them (Reactor developers:
    # reactor designers or project developers). Any other value is dropped.
    @role = role.to_s.presence&.presence_in(@category.role_keys) if @category && @category.role_keys.size > 1
  end

  def plants_list? = category&.plants == true
  def sorts = plants_list? ? PLANT_SORTS : SORTS
  def default_sort = plants_list? ? DEFAULT_PLANT_SORT : DEFAULT_SORT

  # Number of published companies in each bucket, and of plants and sites,
  # for the pills. A company in two buckets counts in both.
  def self.category_counts
    Bucket.counts.merge("plants" => new(category: "plants").plant_scope.count)
  end

  # Each with #connections_count, in the chosen order.
  def companies
    # Evidence is loaded for the HQ gate (DirectoryHelper#company_place), one query for the list.
    ordered(company_scope.select("organizations.*", "(#{company_connections_sql}) AS connections_count"), "organizations.name").preload(:evidence)
  end

  # Each site also gets #units_statuses (one per published unit, for
  # units_summary) and #units_capacity_mw, the sum of its operating units'.
  def plants
    ordered(plant_scope.select("facilities.*", "(#{plant_connections_sql}) AS connections_count",
      "ARRAY(#{units_sql("u.status")}) AS units_statuses",
      "(#{units_sql("SUM(u.capacity_mw) FILTER (WHERE u.status = 'operating')")}) AS units_capacity_mw",
      # For the site's icon: its sourced units' reactor types, and whether the
      # site's own facts are sourced, as its page decides (PlantProfile).
      "ARRAY(#{units_sql("u.reactor_type")} AND #{sourced_sql("u.id")}) AS units_reactor_types",
      "(#{sourced_sql("facilities.id")}) AS site_sourced",
      # What the row shows as capacity: the operating units' sum, else a standalone operating site's own figure.
      "COALESCE((#{units_sql("SUM(u.capacity_mw) FILTER (WHERE u.status = 'operating')")}), " \
        "CASE WHEN facilities.status = 'operating' AND #{sourced_sql("facilities.id")} AND NOT EXISTS (#{units_sql("1")}) THEN facilities.capacity_mw END) AS capacity_total"), "facilities.name")
  end

  # Companies are listed unless the Plants and sites category is chosen.
  def company_scope
    return Organization.none if category&.plants

    scope = Organization.published
    scope = scope.where(id: Bucket.organization_ids(category)) if category
    scope = scope.where(id: tag.organization_ids) if tag
    scope = scope.where(id: Bucket.role_member_ids(role)) if role
    scope = with_technology(scope) if technology
    scope = scope.where(hq_state: state) if state
    # Matching goes last: close names are ranked among the companies the filters leave.
    scope = (fuzzy? ? fuzzy_companies(scope) : matching_companies(scope)) if query
    scope
  end

  # Plants show for the Plants and sites category, and alongside companies in
  # search results. Only sites are listed; reactor units sit under them. A
  # site is public when it's verified, or when at least one of its units is
  # published (#73: a site made from NRC units goes public with its first one).
  def plant_scope
    return Facility.none if (category && !category.plants) || tag
    return Facility.none if category.nil? && query.nil?

    scope = public_sites
    scope = scope.verified.where(state:) if state
    scope = scope.verified.where(facility_type: type) if type
    scope = with_reactor(scope) if reactor
    scope = scope.verified.where(status: STATUS_CHIPS.fetch(status)) if status
    scope = plants_with_technology(scope) if technology
    scope = (fuzzy? ? fuzzy_plants(scope) : matching_plants(scope)) if query
    scope
  end

  def searching? = query.present?
  def fuzzy? = @fuzzy

  # The one unit a search means on each of these plants, as { plant id => unit }, so a result opens at that unit's row (#136).
  # Only a unit the plant's page lists (published and sourced), and only when the words match one unit and not the plant itself:
  # "Browns Ferry 2" means Unit 2; "Browns Ferry" means the plant. A number must match whole: "1" isn't Unit 10.
  def matched_units(plants)
    return {} if query.blank? || fuzzy? || plants.empty?

    normalized = FacilityAlias.normalize(query)
    aliased = normalized.present? ? FacilityAlias.where("normalized_alias LIKE ?", like(normalized)).select(:facility_id) : []
    ids = plants.map(&:id)
    sourced = Evidence.where(subject_type: "Facility").select(:subject_id)
    listed = Facility.published.where(parent_id: ids, id: sourced)
    units = listed.where(*loose_name("facilities.name")).or(listed.where(id: aliased)).includes(:aliases)
      .select { |unit| (query.scan(/\d+/) - [ unit.name, *unit.aliases.map(&:alias) ].join(" ").scan(/\d+/)).empty? }.group_by(&:parent_id)
    # "Plant Vogtle Units 3 & 4" covers several units, so it doesn't answer a search for one of them.
    several = '\m\d{1,3}\M.*\m\d{1,3}\M'
    plants_named = Facility.where(id: ids).where(*loose_name("facilities.name")).where("facilities.name !~ ?", several).ids +
      (normalized.present? ? FacilityAlias.where(facility_id: ids).where("normalized_alias LIKE ? AND normalized_alias !~ ?", like(normalized), several).pluck(:facility_id) : [])
    units.except(*plants_named).select { |_, matched| matched.one? }.transform_values(&:first)
  end

  # The same listing, matching close names instead of exact text.
  def fuzzy_copy = self.class.new(**@args, fuzzy: true)
  def fuzzy_possible? = query.to_s.length >= FUZZY_MINIMUM_LENGTH && !fuzzy?
  def filtered? = technology.present? || state.present? || role.present? || status.present? || type.present? || reactor.present?

  # Filter choices that actually occur in published data.
  # Technologies used by published companies, plants or units, plus their
  # parents (SMR in use offers Fission); then coolant types, which only
  # apply to companies. Only from the kinds of record this listing can show,
  # so every option can match something.
  def technology_options
    @technology_options ||= begin
      companies = Organization.published.select(:id)
      used = [
        (Technology.where(id: OrganizationTechnology.published.where(organization_id: companies).select(:technology_id)) if lists_companies?),
        (Technology.where(id: plant_technology_sources.where.not(technology_id: nil).select(:technology_id)) if lists_plants?)
      ].compact.reduce { |all, one| all.or(one) } || Technology.none
      techs = Technology.where(id: used.select(:id)).or(Technology.where(id: used.select(:parent_id)))
        .order(:name).map { |t| [ t.name, t.key ] }
      coolants = Role.where(parent: Role.find_by(key: "coolant"))
        .where(id: OrganizationRole.published.where(organization_id: companies).select(:role_id))
        .order(:name).map { |r| [ "#{r.name} coolant", r.key ] }
      lists_companies? ? techs + coolants : techs
    end
  end

  # States of published companies and of verified public sites (a pending
  # site's own place isn't public, and units aren't checked), from the kinds
  # of record this listing can show, so every option can match.
  def state_options
    @state_options ||= [ (Organization.published.distinct.pluck(:hq_state) if lists_companies?),
                         (public_sites.verified.distinct.pluck(:state) if lists_plants?) ]
      .compact.flatten.compact_blank.uniq.sort
  end

  # The count under each status chip, with every other filter applied (the chosen status doesn't narrow its own row of
  # chips). { "operating" => 19, ... }, plus "all".
  def status_counts
    @status_counts ||= begin
      base = self.class.new(**@args, status: nil, fuzzy: fuzzy?)
      scope = base.plant_scope.verified
      counts = scope.group(:status).count
      STATUS_CHIPS.transform_values { |statuses| statuses.sum { |s| counts[s].to_i } }.merge("all" => base.plant_scope.count)
    end
  end

  # The kinds of site that have rows, as [label, key] for the Type filter.
  def type_options
    @type_options ||= public_sites.verified.where.not(facility_type: nil).distinct.pluck(:facility_type)
      .filter_map { |key| [ DirectoryHelper::FACILITY_TYPE_LABELS[key], key ] if DirectoryHelper::FACILITY_TYPE_LABELS[key] }.sort_by(&:first)
  end

  # The reactor types that have rows (a verified site's or a published unit's), as [label, key].
  def reactor_options
    @reactor_options ||= plant_technology_sources.where(id: Evidence.where(subject_type: "Facility").select(:subject_id)).where.not(reactor_type: [ nil, "" ]).distinct.pluck(:reactor_type)
      .map { |key| [ DirectoryHelper::REACTOR_TYPE_LABELS.fetch(key.upcase, key), key ] }.sort_by(&:first)
  end

  # Companies show unless the Plants and sites category is chosen; plants
  # show in that category and alongside companies in search results.
  def lists_companies? = !category&.plants
  def lists_plants? = category ? category.plants : query.present? && tag.nil?

  # Sites the public can see: verified ones, and pending ones with at least
  # one published unit (#73). A rejected or unpublished site never shows.
  def public_sites = Facility.published.where(parent_id: nil)

  # Public sites and the published units under them.
  def public_facilities
    Facility.where(id: public_sites.select(:id)).or(Facility.published.where(parent_id: public_sites.select(:id)))
  end

  # Where a plant's technology can come from, as plants_with_technology reads
  # it: a verified site's own, or a published unit's under a public site.
  def plant_technology_sources
    Facility.where(id: public_sites.verified.select(:id)).or(Facility.published.where(parent_id: public_sites.select(:id)))
  end

  private
    # Name or any alias (compared normalized, as the matcher does); a role or
    # technology whose name or key matches ("SMR", "enrichment"); or any
    # party to a published deal or plant link whose description matches
    # ("HALEU"). Role descriptions aren't searched: they're too general to
    # point at anyone.
    def matching_companies(scope)
      by_role = OrganizationRole.published.joins(:role)
        .where("roles.name ILIKE :q OR roles.key ILIKE :q", q: like(query)).select(:organization_id)
      by_tech = OrganizationTechnology.published.joins(:technology)
        .where("technologies.name ILIKE :q OR technologies.key ILIKE :q", q: like(query)).select(:organization_id)
      deals = Relationship.published.where("relationships.description ILIKE ?", like(query))
      plant_links = FacilityRelationship.published.where("facility_relationships.description ILIKE ?", like(query))
      matches = [ by_role, by_tech, deals.select(:from_organization_id), deals.select(:to_organization_id), plant_links.select(:organization_id) ]

      # A query of only punctuation normalizes to "", which would match every alias.
      normalized = OrganizationAlias.normalize(query)
      matches << OrganizationAlias.where("normalized_alias LIKE ?", like(normalized)).select(:organization_id) if normalized.present?

      matches.reduce(scope.where(*loose_name("organizations.name"))) { |all, ids| all.or(scope.where(id: ids)) }
    end

    # The site's name, a published unit's name ("Vogtle Unit 3" finds Plant
    # Vogtle), a technology of a verified site or published unit ("SMR"), or
    # a link to the site or a unit whose description matches, if the plant
    # page shows that link (PlantProfile#links: published, on a verified site
    # or unit, sourced and current).
    def matching_plants(scope)
      units = Facility.published.where.not(parent_id: nil).where(*loose_name("facilities.name")).select(:parent_id)
      links = FacilityRelationship.published.where("facility_relationships.description ILIKE ?", like(query))
        .where(facility_id: Facility.verified.select(:id))
        .where(id: Evidence.where(subject_type: "FacilityRelationship").select(:subject_id))
        .where("facility_relationships.ended_on IS NULL OR facility_relationships.ended_on > ?", Date.current)
      linked = Facility.where(id: links.select(:facility_id))
      linked_sites = Facility.where(id: linked.select(:id)).or(Facility.where(id: linked.select(:parent_id))).select(:id)
      techs = Technology.where("technologies.name ILIKE :q OR technologies.key ILIKE :q", q: like(query)).select(:id)
      tech_units = Facility.published.where.not(parent_id: nil).where(technology_id: techs).select(:parent_id)
      # Other names a plant goes by ("TMI-1" finds Crane), on the site or a unit.
      # A query of only punctuation normalizes to "", which would match them all.
      normalized = FacilityAlias.normalize(query)
      aliased = normalized.present? ? FacilityAlias.where("normalized_alias LIKE ?", like(normalized)).select(:facility_id) : []
      # A site's own aliases, and those of its published units only (as with unit names).
      alias_sites = Facility.where(id: aliased).or(Facility.where(id: Facility.published.where(id: aliased).select(:parent_id))).select(:id)

      scope.where(*loose_name("facilities.name")).or(scope.where(id: units)).or(scope.where(id: linked_sites))
        .or(scope.verified.where(technology_id: techs)).or(scope.where(id: tech_units)).or(scope.where(id: alias_sites))
    end

    # Verified sites with the reactor type, or any public site with a published unit of it.
    def with_reactor(scope)
      # Only sourced facts, as the profile and the row icon use them.
      sourced = Evidence.where(subject_type: "Facility").select(:subject_id)
      units = Facility.published.where.not(parent_id: nil).where(reactor_type: reactor).where(id: sourced).select(:parent_id)
      scope.verified.where(reactor_type: reactor).where(id: sourced).or(scope.where(id: units))
    end

    # A technology key (fission, smr) or a coolant sub-role key (molten_salt).
    # Verified sites whose own technology, or any public site whose published
    # unit's, is the chosen one or a sub-technology of it. Coolant is a
    # company role, so it hides plants.
    def plants_with_technology(scope)
      technology_record = Technology.find_by(key: technology)
      return scope.none unless technology_record

      tech_ids = Technology.where(id: technology_record.id).or(Technology.where(parent_id: technology_record.id)).select(:id)
      units = Facility.published.where.not(parent_id: nil).where(technology_id: tech_ids).select(:parent_id)
      scope.verified.where(technology_id: tech_ids).or(scope.where(id: units))
    end

    # A technology includes its sub-technologies: Fission includes SMR.
    def with_technology(scope)
      if (technology_record = Technology.find_by(key: technology))
        tech_ids = Technology.where(id: technology_record.id).or(Technology.where(parent_id: technology_record.id)).select(:id)
        scope.where(id: OrganizationTechnology.published.where(technology_id: tech_ids).select(:organization_id))
      elsif (coolant = Role.where(parent: Role.find_by(key: "coolant")).find_by(key: technology))
        scope.where(id: OrganizationRole.published.where(role: coolant).select(:organization_id))
      else
        scope
      end
    end

    def company_connections_sql
      <<~SQL.squish
        SELECT COUNT(*) FROM relationships r WHERE r.id IN (#{Relationship.published.select(:id).to_sql})
          AND (r.from_organization_id = organizations.id OR r.to_organization_id = organizations.id)
        ) + (
        SELECT COUNT(*) FROM facility_relationships fr WHERE fr.id IN (#{FacilityRelationship.published.select(:id).to_sql})
          AND fr.organization_id = organizations.id
      SQL
    end

    # Links to the site itself or to any of its units.
    def plant_connections_sql
      <<~SQL.squish
        SELECT COUNT(*) FROM facility_relationships fr WHERE fr.id IN (#{FacilityRelationship.published.select(:id).to_sql})
          AND fr.facility_id IN (SELECT u.id FROM facilities u WHERE u.id = facilities.id OR u.parent_id = facilities.id)
      SQL
    end

    # An aggregate over a site's published units.
    def sourced_sql(id) = "EXISTS (SELECT 1 FROM evidence e WHERE e.subject_type = 'Facility' AND e.subject_id = #{id})"

    def units_sql(aggregate)
      "SELECT #{aggregate} FROM facilities u WHERE u.parent_id = facilities.id " \
        "AND u.id IN (#{Facility.published.where.not(parent_id: nil).select(:id).to_sql})"
    end

    # When searching, names (or a company's aliases) that start with the
    # query come first, then names that contain it, then matches through a
    # role, technology or deal; the chosen sort orders within each band.
    def ordered(scope, name_column)
      return scope.order(fuzzy_position_sql(name_column)) if fuzzy? && query

      scope = scope.order(relevance_sql(name_column, aliases: name_column == "organizations.name")) if query
      return scope.order(name_column) if sort == "name"
      # The Plants and sites list: largest first (rows with no capacity last) or A to Z.
      # Ties (no capacity): rows with sourced facts before the bare names.
      return scope.order(Arel.sql("capacity_total DESC NULLS LAST"), Arel.sql("site_sourced DESC"), name_column) if plants_list?

      scope.order(Arel.sql("connections_count DESC"), name_column)
    end

    def relevance_sql(name_column, aliases: false)
      prefix = "#{ActiveRecord::Base.sanitize_sql_like(query)}%"
      Arel.sql(ActiveRecord::Base.sanitize_sql_array(
        [ "CASE WHEN #{name_column} ILIKE ? OR #{alias_match_sql(aliases, :prefix)} THEN 0 " \
          "WHEN #{name_column} ILIKE ? OR #{alias_match_sql(aliases, :contains)} THEN 1 ELSE 2 END",
          prefix, like(query) ]
      ))
    end

    # A company alias that starts with or contains the query, compared
    # normalized as search does ("Kairos Power, LLC").
    def alias_match_sql(aliases, position)
      normalized = OrganizationAlias.normalize(query)
      return "FALSE" unless aliases && normalized.present?

      escaped = ActiveRecord::Base.sanitize_sql_like(normalized)
      pattern = position == :prefix ? "#{escaped}%" : "%#{escaped}%"
      ActiveRecord::Base.sanitize_sql_array([
        "EXISTS (SELECT 1 FROM organization_aliases oa WHERE oa.organization_id = organizations.id AND oa.normalized_alias LIKE ?)", pattern
      ])
    end

    # Close names, best match first (at most FUZZY_LIMIT) among the records the
    # filters (category, tag, role, state, technology) already leave: the query against each
    # name and alias by trigram similarity, as typed, as a part of the name
    # ("westinghous"), and with spaces and punctuation dropped ("next era").
    def fuzzy_companies(scope)
      @fuzzy_company_ids ||= fuzzy_ids(
        "SELECT o.id AS id, #{fuzzy_score_sql("o.name")} AS score FROM organizations o WHERE o.id IN (#{scope.select(:id).to_sql}) UNION ALL " \
        "SELECT oa.organization_id, #{fuzzy_score_sql("oa.alias")} FROM organization_aliases oa WHERE oa.organization_id IN (#{scope.select(:id).to_sql})"
      )
      scope.where(id: @fuzzy_company_ids)
    end

    def fuzzy_plants(scope)
      @fuzzy_plant_ids ||= fuzzy_ids(
        "SELECT f.id AS id, #{fuzzy_score_sql("f.name")} AS score FROM facilities f WHERE f.id IN (#{scope.select(:id).to_sql}) UNION ALL " \
        "SELECT fa.facility_id, #{fuzzy_score_sql("fa.alias")} FROM facility_aliases fa WHERE fa.facility_id IN (#{scope.select(:id).to_sql})"
      )
      scope.where(id: @fuzzy_plant_ids)
    end

    def fuzzy_ids(union)
      rows = ActiveRecord::Base.connection.select_rows(
        "SELECT id FROM (SELECT id, MAX(score) AS best FROM (#{union}) scored WHERE score >= #{FUZZY_THRESHOLD} GROUP BY id) ranked ORDER BY best DESC, id LIMIT #{FUZZY_LIMIT}"
      )
      rows.flatten.map(&:to_i)
    end

    def fuzzy_score_sql(column)
      squeezed = "regexp_replace(lower(#{column}), '[^a-z0-9]', '', 'g')"
      ActiveRecord::Base.sanitize_sql_array([
        "GREATEST(similarity(lower(#{column}), :q), word_similarity(:q, lower(#{column})), similarity(#{squeezed}, :squeezed))",
        { q: query.downcase, squeezed: query.downcase.gsub(/[^a-z0-9]/, "") }
      ])
    end

    # The close names in their order of closeness, not A to Z.
    def fuzzy_position_sql(name_column)
      ids = name_column.start_with?("facilities") ? (@fuzzy_plant_ids || []) : (@fuzzy_company_ids || [])
      Arel.sql(ids.empty? ? "#{name_column}" : "array_position(ARRAY[#{ids.map(&:to_i).join(",")}]::bigint[], #{name_column.sub(/\.name\z/, ".id")})")
    end

    def like(text) = "%#{ActiveRecord::Base.sanitize_sql_like(text.to_s)}%"

    # A name matches the search as typed, or with spacing and punctuation
    # ignored ("next era" finds NextEra), or with every word of it somewhere
    # in the name ("brown ferry" finds Browns Ferry) (#431). Units are stored
    # without the word, so "browns ferry unit 2" also reads as "browns ferry 2" (#136).
    def loose_name(column)
      compacts = [ query, query.gsub(/\bunits?\W*(?=\d)/i, "") ].map { |text| text.downcase.gsub(/[^a-z0-9]/, "") }.uniq
      tokens = query.downcase.scan(/[a-z0-9]+/)
      # A short token ("5" in "Vogtle Unit 5") would match anywhere, so the
      # every-word match isn't used then: it would find Unit 3.
      words = tokens.any? { |word| word.length < 2 } ? [] : tokens
      sql = [ "#{column} ILIKE ?" ]
      binds = [ like(query) ]
      compacts.select { |compact| compact.length >= 3 }.each do |compact|
        sql << "regexp_replace(lower(#{column}), '[^a-z0-9]', '', 'g') LIKE ?"
        binds << like(compact)
      end
      if words.size > 1
        sql << "(#{([ "#{column} ILIKE ?" ] * words.size).join(' AND ')})"
        binds.concat(words.map { |word| like(word) })
      end
      [ sql.join(" OR "), *binds ]
    end
end
