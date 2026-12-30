# Records as Data Quality reads them through its API: as stored, whatever their status, with who decided them and the
# quotes behind them. Reads only. Times are UTC. The tables are ones Metabase's read-only role already reads
# (Metabase::ReadonlyRole::READABLE_TABLES), plus the checker's verdicts, which GET /api/dq/checker already returns.
module DqRecords
  # Rows of each kind a company or plant's own record shows; /api/dq/links pages through more.
  LIST = 200
  LINKS = { "category" => OrganizationRole, "tag" => OrganizationTechnology, "company_link" => Relationship,
            "plant_link" => FacilityRelationship }.freeze
  SUBJECTS = %w[Organization OrganizationRole OrganizationTechnology Facility Relationship FacilityRelationship DealTerm
                LicensingStage NewsItem].freeze
  CLAIM = %w[id kind status subject_type subject_id proposed_subject payload quote notes reviewed_by ai_recommendation ai_reason
             ai_confidence ai_model nuclear_work dq_recommendation dq_reason dq_by].freeze

  module_function

  def claims(claims)
    # The page's address without its stored text, which can be megabytes.
    sources = Source.where(id: claims.map(&:source_id)).select(:id, :url).index_by(&:id)
    verdicts = CheckerVerdict.where(candidate_id: claims.map(&:id)).order(:id).index_by(&:candidate_id) # the latest of each
    claims.map do |claim|
      source, verdict = sources[claim.source_id], verdicts[claim.id]
      claim.attributes.slice(*CLAIM).merge("ai_confidence" => claim.ai_confidence&.to_f, "ai_checked_at" => at(claim.ai_checked_at),
        "dq_at" => at(claim.dq_at), "reviewed_at" => at(claim.reviewed_at), "created_at" => at(claim.created_at),
        "source" => { id: source.id, url: source.url },
        "checker" => verdict && { field: verdict.field, verdict: verdict.verdict, reason: verdict.reason,
          confidence: verdict.confidence&.to_f, at: at(verdict.created_at) })
    end
  end

  # By number or slug; a slug it used to have finds it too.
  def find(model, id_or_slug)
    value = id_or_slug.to_s
    return model.find_by(id: value) if value.match?(/\A\d{1,18}\z/)

    model.find_by(slug: value) || model.find_by(id: FormerSlug.where(sluggable_type: model.name, slug: value).pick(:sluggable_id))
  end

  # Every word somewhere in its name, or in one of its other names.
  def named(model, aliases, owner, name)
    has_words = ->(scope, column) do
      name.split.reduce(scope) { |found, word| found.where("#{column} ILIKE ?", "%#{model.sanitize_sql_like(word)}%") }
    end
    has_words.(model.all, "name").or(model.where(id: has_words.(aliases.all, "alias").select(owner)))
  end

  def brief(record) = record && { id: record.id, slug: record.slug, name: record.name, status: record.verification_status }

  def company(company)
    lists = { categories: "category", tags: "tag", company_links: "company_link", plant_links: "plant_link" }
      .transform_values { |type| [ type, links(type, company: company.id) ] }
    stored(company).merge(other_names: company.aliases.order(:id).pluck(:alias),
      **lists.transform_values { |type, scope| link_rows(type, scope.order(:id).limit(LIST).to_a) },
      totals: lists.transform_values { |_, scope| scope.count })
  end

  def plant(plant)
    scope = links("plant_link", plant: plant.id)
    stored(plant).merge(other_names: FacilityAlias.where(facility_id: plant.id).order(:id).pluck(:alias),
      technology: plant.technology&.key, part_of: brief(plant.parent),
      units: Facility.where(parent_id: plant.id).order(:id).map { |unit| brief(unit) },
      company_links: link_rows("plant_link", scope.order(:id).limit(LIST).to_a), totals: { company_links: scope.count })
  end

  def links(type, company: nil, plant: nil)
    scope = LINKS.fetch(type).all
    scope = scope.where(facility_id: plant) if plant
    return scope unless company

    type == "company_link" ? scope.where(from_organization_id: company).or(scope.where(to_organization_id: company)) : scope.where(organization_id: company)
  end

  def keys(type)
    case type
    when "category" then Role.pluck(:key)
    when "tag" then Technology.pluck(:key)
    else LINKS.fetch(type).relationship_types.keys
    end
  end

  def with_keys(type, scope, keys)
    case type
    when "category" then scope.where(role_id: Role.where(key: keys).select(:id))
    when "tag" then scope.where(technology_id: Technology.where(key: keys).select(:id))
    else scope.where(relationship_type: keys)
    end
  end

  ENDS = { "category" => %i[organization role], "tag" => %i[organization technology],
           "company_link" => %i[from_organization to_organization], "plant_link" => %i[organization facility] }.freeze

  def link_rows(type, links)
    ActiveRecord::Associations::Preloader.new(records: links, associations: ENDS.fetch(type)).call
    quotes = quotes(LINKS.fetch(type).name, links.map(&:id))
    links.map { |link| { id: link.id, **ends(type, link), **decided(link), quotes: quotes.fetch(link.id, []) } }
  end

  def ends(type, link)
    case type
    when "category" then { key: link.role.key, company: brief(link.organization) }
    when "tag" then { key: link.technology.key, company: brief(link.organization) }
    when "company_link"
      { key: link.relationship_type, from: brief(link.from_organization), to: brief(link.to_organization), **details(link) }
    else
      { key: link.relationship_type, company: brief(link.organization), plant: brief(link.facility),
        ownership_pct: link.ownership_pct&.to_f, **details(link) }
    end
  end

  def details(link) = { description: link.description, short_phrase: link.short_phrase, started_on: link.started_on, ended_on: link.ended_on }

  def decided(record)
    { status: record.verification_status, verified_by: record.verified_by, verified_at: at(record.verified_at),
      confidence: record.confidence&.to_f, created_at: at(record.created_at) }
  end

  # Every column (numbers as numbers), its quotes, and the last decision about it: why it was taken off, or what it was merged into.
  def stored(record)
    event = VerificationEvent.where(subject_type: record.class.name, subject_id: record.id).order(:id).last
    record.attributes.transform_values { |value| plain(value) }.symbolize_keys.merge(
      quotes: quotes(record.class.name, [ record.id ]).fetch(record.id, []),
      last_decision: event && { from: event.from_status, to: event.to_status, by: event.by, at: at(event.created_at), reason: event.reason,
        context: event.context })
  end

  def quotes(type, ids)
    rows = Evidence.where(subject_type: type, subject_id: ids).order(:id).to_a
    urls = Source.where(id: rows.map(&:source_id)).pluck(:id, :url).to_h
    rows.group_by(&:subject_id).transform_values do |group|
      group.map { |row| { id: row.id, quote: row.quote, url: urls[row.source_id], source_id: row.source_id, fields: row.fields, found_by: row.found_by } }
    end
  end

  def plain(value)
    case value
    when BigDecimal then value.to_f
    when Time then at(value)
    else value
    end
  end

  def at(time) = time&.utc&.iso8601
end
