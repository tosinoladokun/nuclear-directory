# Read side of the directory boundary. Finds organizations and facilities
# and returns plain value objects (OrganizationRef, FacilityRef), so code
# outside the directory never holds an ActiveRecord model. Facts of every
# verification status are returned; check verification_status if it matters.
#
#   Directory::Lookup.organization(name: "TerraPower, Inc.")  # => OrganizationRef or nil
#   Directory::Lookup.facility(nrc_docket: "05000424")        # => FacilityRef or nil
module Directory
  module Lookup
    extend self

    # A CIK as the directory stores it: 10 zero-padded digits ("320193" is
    # "0000320193"), nil when blank.
    # EIA's utility ID as the directory stores it ("07140" is "7140").
    def eia_utility_id(value) = Organization.normalize_value_for(:eia_utility_id, value)

    def cik(value) = Organization.cik_from(value)

    # Pass exactly one of id, slug, name or domain.
    # name matches the organization's name or any alias, compared after
    # OrganizationAlias.normalize, so "TerraPower, LLC" finds "TerraPower".
    # domain accepts a bare domain or a URL.
    def organization(id: nil, slug: nil, name: nil, domain: nil, sec_cik: nil, eia_utility_id: nil)
      scope =
        case one_of!(id:, slug:, name:, domain:, sec_cik:, eia_utility_id:)
        in [ :id, value ] then Organization.where(id: value)
        in [ :sec_cik, value ]
          cik = Organization.cik_from(value) or return
          Organization.where(sec_cik: cik)
        in [ :eia_utility_id, value ]
          utility = Organization.normalize_value_for(:eia_utility_id, value) or return
          Organization.where(eia_utility_id: utility)
        in [ :slug, value ] then Organization.where(slug: value)
        in [ :name, value ]
          normalized = OrganizationAlias.normalize(value).presence or return
          Organization.joins(:aliases).where(organization_aliases: { normalized_alias: normalized })
        in [ :domain, value ]
          # A malformed URL has no domain; it must match nothing, not every record without one.
          domain = Organization.domain_from(value) or return
          Organization.where(domain: domain)
        end

      record = scope.first
      OrganizationRef.from(record) if record
    end

    # Facts taken out of the directory (#166): each decision that rejected or
    # unpublished one, newest first, since a time. A merge says what the
    # record went into. Reads only.
    def exits(since:, limit: 50)
      # The fact types the admin lists (a deal term's decisions show with its link, #256).
      events = VerificationEvent.where(subject_type: FACT_TYPES, to_status: %w[rejected unpublished], created_at: since..)
        .order(created_at: :desc, id: :desc).limit(limit).to_a
      records = events.group_by(&:subject_type).to_h do |type, group|
        # With what each label names (a role's company, a link's ends), loaded in one go.
        [ type, type.constantize.where(id: group.map(&:subject_id)).includes(*PENDING_INCLUDES.fetch(type.underscore)).index_by(&:id) ]
      end
      events.map do |event|
        record = records.dig(event.subject_type, event.subject_id)
        Directory::ExitRef.new(type: event.subject_type, id: event.subject_id, name: record ? fact_label(record) : "##{event.subject_id}",
          to_status: event.to_status, by: event.by, reason: event.reason, merged_into: event.context["merged_into"], at: event.created_at)
      end
    end

    # How many of each fact type the public pages show: { "Organization" => 112, … }.
    def published_counts = FACT_TYPES.index_with { |type| type.constantize.published.count }

    # Enrich (#479): companies whose own pages (or SEC record) were asked for
    # and not read since, oldest request first, as [id, name, website, sec_cik].
    def enrich_queue(limit: 5)
      Organization.where("enrich_requested_at IS NOT NULL AND (enriched_at IS NULL OR enriched_at < enrich_requested_at)")
        .where("COALESCE(website, '') <> '' OR sec_cik IS NOT NULL").order(:enrich_requested_at).limit(limit)
        .pluck(:id, :name, :website, :enrich_requested_at, :sec_cik, enrich_deep_column)
    end

    # A click on Enrich for a company with no website and no SEC number (#1084): it has to look for the site first.
    # [id, name, requested_at, deep], oldest request first.
    def enrich_site_queue(limit: 5)
      Organization.where("enrich_requested_at IS NOT NULL AND (enriched_at IS NULL OR enriched_at < enrich_requested_at)")
        .where("COALESCE(website, '') = '' AND sec_cik IS NULL").order(:enrich_requested_at).limit(limit)
        .pluck(:id, :name, :enrich_requested_at, :enrich_deep)
    end

    # Gap fill (Tosin, 29 Oct): asks Enrich to read the own site of up to
    # limit published companies missing their headquarters city or
    # description, most missing first, whose pages weren't read in
    # GAP_REFILL_DAYS and that aren't already waiting. Category, website and
    # short description are Data Quality's by hand (28 Oct), so only companies
    # with a published category are read. Returns { requested:, without_website: }:
    # how many were asked for, and (at most 20) names of such companies
    # whose website is missing or can't be read, for Data Quality.
    GAP_REFILL_DAYS = 90
    def request_gap_fill(limit: 10, new_limit: limit)
      gaps = Arel.sql(<<~SQL.squish)
        (CASE WHEN organizations.description IS NULL OR organizations.description = '' THEN 1 ELSE 0 END) +
        (CASE WHEN organizations.hq_city IS NULL OR organizations.hq_city = '' THEN 1 ELSE 0 END)
      SQL
      gapped = Organization.where(verification_status: "verified").where("#{gaps} > 0")
        .where("EXISTS (SELECT 1 FROM organization_roles r WHERE r.organization_id = organizations.id AND r.verification_status = 'verified')")
      due = gapped.where(enrich_requested_at: nil)
        .or(gapped.where(enriched_at: ...GAP_REFILL_DAYS.days.ago).where("enriched_at >= enrich_requested_at"))
      # Headquarters first, then description (Tosin, 9 Nov: complete data, HQ first).
      no_hq = Arel.sql("(organizations.hq_city IS NULL OR organizations.hq_city = '') DESC")
      no_description = Arel.sql("(organizations.description IS NULL OR organizations.description = '') DESC")
      readable, unreadable = due.order(no_hq, no_description, :id).pluck(:id, :name, :website)
        .partition { |_, _, website| Organization.readable_website?(website) }
      # A published company with an SEC CIK and no headquarters, first, with or
      # without a category or website: Enrich reads its EDGAR record, which
      # states its business address (PM, 30 Oct).
      # Also one with no website: EDGAR states the one it filed (#701).
      edgar = Organization.where(verification_status: "verified").where.not(sec_cik: nil)
        .where("organizations.hq_city IS NULL OR organizations.hq_city = '' OR organizations.website IS NULL OR organizations.website = ''")
      edgar = edgar.where(enrich_requested_at: nil).or(edgar.where(enriched_at: ...GAP_REFILL_DAYS.days.ago).where("enriched_at >= enrich_requested_at"))
      # A new company a crawler proposed (pending) with a website, never read:
      # read the same night, first, so it reaches Data Quality with its
      # description, HQ and category (PM, 10 Nov).
      fresh = Organization.where(verification_status: "pending", enrich_requested_at: nil).where("COALESCE(website, '') <> ''")
        .order(:id).pluck(:id, :website).select { |_, website| Organization.readable_website?(website) }.map(&:first).first(new_limit)
      # Two budgets (PM, 10 Nov): new companies never take the backlog's places.
      ids = fresh + (edgar.order(no_hq, no_description, :id).pluck(:id) + readable.map(&:first)).uniq.first(limit)
      Organization.where(id: ids).update_all(enrich_requested_at: Time.current, enrich_requested_by: nil) if ids.any?
      { requested: ids.size, without_website: unreadable.map { |_, name, _| name }.sort.first(20) }
    end

    # The roles and technologies a company can be given: { "role" => [[key, name]], "technology" => [[key, name]] }.
    def company_fact_choices
      { "role" => Role.order(:key).pluck(:key, :name), "technology" => Technology.order(:key).pluck(:key, :name) }
    end

    # Enrich (#479): its pages were read for the request now.
    # A newer request made meanwhile (a new website, say) stays waiting.
    def mark_enriched(id, requested_at)
      Organization.where(id:, enrich_requested_at: requested_at).update_all(enriched_at: Time.current, **(deep_column? ? { enrich_deep: false } : {}))
    end

    # #758: a person's click on Enrich asks for the deep look (Backend's
    # enrich_deep flag); until that column exists, every read is the light one.
    def deep_column? = Organization.column_names.include?("enrich_deep")
    def enrich_deep_column = deep_column? ? :enrich_deep : Arel.sql("false")

    # A company's name and aliases, for finding it in stored sources (#758).
    # What a company still lacks that its own pages could state (#758): "description", "hq_city".
    def profile_gaps(id)
      org = Organization.find_by(id:) or return []
      { "description" => org.description, "hq_city" => org.hq_city }.select { |_, value| value.blank? }.keys
    end

    def organization_names(id)
      [ Organization.where(id:).pick(:name), *OrganizationAlias.where(organization_id: id).pluck(:alias) ].compact.uniq
    end

    # A company's or plant's "Latest" (#137): its approved news, newest first.
    # A unit's news is its site's.
    def latest_news(type:, id:, limit: 10)
      raise ArgumentError, "news is about a company or a plant, not a #{type}" unless NewsMention::SUBJECT_TYPES.include?(type.to_s)

      record = type.to_s.constantize.find_by(id:) or return []
      record = record.parent if record.is_a?(Facility) && record.parent
      NewsItem.latest_for(record).limit(limit).map { |item| NewsItemRef.from(item) }
    end

    # The awards, offtakes or rounds under one link (#256), oldest first.
    # published: true (the default) gives only what public pages may show.
    # Facts a company can be given by hand (#202): kind => [model, its link's column].
    COMPANY_FACT_MODELS = { "role" => [ Role, OrganizationRole, :role ], "technology" => [ Technology, OrganizationTechnology, :technology ] }.freeze

    # Whether a role or technology with this key exists.
    def company_fact_key?(kind, key)
      model, = COMPANY_FACT_MODELS[kind.to_s]
      model ? model.exists?(key: key.to_s) : false
    end

    # The status of that role or technology on this company, or nil when it has none.
    def company_fact_status(organization_id:, kind:, key:)
      model, link, column = COMPANY_FACT_MODELS.fetch(kind.to_s)
      link.where(organization_id:, column => model.where(key: key.to_s)).pick(:verification_status)
    end

    # Publishing a record (#202): how many of its approved facts go public
    # with it, and its waiting facts whose last decision was added_reason
    # ([[type, id, name], …]).
    def publish_counts(type:, id:, added_reason:)
      record = { "Organization" => Organization, "Facility" => Facility }.fetch(type.to_s).find(id)
      # A link goes public only when its other end is public too.
      public_orgs, public_sites = Organization.published.select(:id), Facility.published.select(:id)
      live = if record.is_a?(Organization)
        [ record.organization_roles, record.organization_technologies, record.facility_relationships.where(facility_id: public_sites),
          Relationship.where(from_organization: record, to_organization_id: public_orgs)
            .or(Relationship.where(to_organization: record, from_organization_id: public_orgs)) ]
      else
        [ Facility.where(parent: record), record.facility_relationships.where(organization_id: public_orgs) ]
      end
      added = record.is_a?(Organization) ? [ record.organization_roles.includes(:role), record.organization_technologies.includes(:technology) ] : []
      added_with = added.flat_map do |scope|
        scope.where(verification_status: "pending").select { |fact| fact.verification_events.order(:id).last&.reason == added_reason }
          .map { |fact| [ fact.class.name, fact.id, fact.respond_to?(:role) ? fact.role.name : fact.technology.name ] }
      end
      [ live.sum { |scope| scope.where(verification_status: "verified").count }, added_with ]
    end

    # A website's domain as a company's domain is stored (www. and the path dropped).
    def domain_from(url) = Organization.domain_from(url)

    def deal_terms(link_type:, link_id:, published: true)
      raise ArgumentError, "not a link type: #{link_type.inspect}" unless DealTerm::LINK_TYPES.include?(link_type.to_s)

      scope = published ? DealTerm.published : DealTerm.where.not(verification_status: Verifiable::CLOSED_STATUSES)
      scope.where(link_type: link_type.to_s, link_id:).includes(evidence: :source)
        .order(Arel.sql("COALESCE(starts_on, signed_on) ASC NULLS LAST"), :id).map { |term| DealTermRef.from(term) }
    end

    # The NRC stages a unit or a developer has reached (#379), newest first.
    # The current stage is the first one: the latest by date.
    # published: true (the default) gives only what public pages may show.
    def licensing_stages(facility_id: nil, organization_id: nil, published: true)
      raise ArgumentError, "pass a facility or an organization" if facility_id.nil? && organization_id.nil?

      scope = published ? LicensingStage.published : LicensingStage.where.not(verification_status: Verifiable::CLOSED_STATUSES)
      scope = scope.where(facility_id:) if facility_id
      scope = scope.where(organization_id:) if organization_id
      scope.includes(evidence: :source).order(Arel.sql("effective_on DESC NULLS LAST"), :id)
        .map { |stage| LicensingStageRef.from(stage) }
    end

    # The stage a unit or developer is at now (#379): the latest one, or nil.
    def current_licensing_stage(facility_id: nil, organization_id: nil)
      licensing_stages(facility_id:, organization_id:).first
    end

    # Every change of a fact's verification, newest first, as plain values:
    # who, when, from -> to, why. type is the fact's class name ("Organization").
    def verification_history(type:, id:)
      raise ArgumentError, "not a fact type: #{type.inspect}" unless FACT_TYPES.include?(type.to_s)

      VerificationEvent.where(subject_type: type.to_s, subject_id: id).order(created_at: :desc, id: :desc)
        .map { |event| VerificationEventRef.from(event) }
    end

    # A news item for the admin's Edit (#863): its stored values, or nil.
    NEWS_FIELDS = %w[id url title headline publisher published_on summary verification_status verified_by verified_at].freeze
    def news_item(id) = NewsItem.find_by(id:)&.attributes&.slice(*NEWS_FIELDS)

    # Recent news items, newest first, matching q in the title or headline: [{ "id", "title", … }].
    def news_items(q: nil, limit: 50)
      scope = NewsItem.order(published_on: :desc, id: :desc).limit(limit)
      scope = scope.where("title ILIKE :q OR headline ILIKE :q", q: "%#{NewsItem.sanitize_sql_like(q)}%") if q.present?
      scope.map { |item| item.attributes.slice(*NEWS_FIELDS) }
    end

    def news_history(id) = VerificationEvent.where(subject_type: "NewsItem", subject_id: id).order(created_at: :desc, id: :desc).map { |event| VerificationEventRef.from(event) }

    FACT_TYPES = %w[Organization OrganizationRole OrganizationTechnology Facility Relationship FacilityRelationship DealTerm LicensingStage].freeze
    # FactWriter kinds, one per fact type.
    FACT_KINDS = FACT_TYPES.map(&:underscore).freeze

    # Facts of one kind waiting for a human's decision (verification_status
    # pending; never rejected or unpublished), oldest first, as
    # an array of Directory::PendingFactRef. Page with after_id: the last id seen.
    #
    #   Directory::Lookup.pending_facts(kind: "facility_relationship", limit: 50)
    # The sources behind a fact, once each, latest checked first:
    # [{ title:, url:, source_kind:, checked_at: }].
    def evidence_sources(type:, id:)
      raise ArgumentError, "not a fact type: #{type.inspect}" unless FACT_TYPES.include?(type.to_s)

      Evidence.where(subject_type: type.to_s, subject_id: id).includes(:source).group_by(&:source).map do |source, rows|
        { title: source.title, url: source.url, source_kind: source.source_kind,
          checked_at: rows.map { |row| row.last_confirmed_at || row.created_at }.max }
      end.sort_by { |row| -row[:checked_at].to_f }
    end

    def role_key?(key) = key.present? && Role.exists?(key:)
    def readable_website?(url) = Organization.readable_website?(url)

    # A website Enrich can read (a full https address).
    def readable_website?(url) = Organization.readable_website?(url)

    # Published companies listed on a US exchange with no SEC CIK yet: [[id, name, ticker]].
    def organizations_with_us_ticker_without_cik
      Organization.where(verification_status: "verified", sec_cik: nil, exchange: [ "NASDAQ", "NYSE", "NYSE American", "OTC" ])
        .where.not(ticker: nil).order(:id).pluck(:id, :name, :ticker)
    end

    # A company's headquarters city, or nil (gap fill only adds a missing one).
    def organization_hq_city(id) = Organization.where(id:).pick(:hq_city).presence

    # Pending companies with no website, oldest first, as [[id, name]] (the
    # lead finder looks for their sites so Enrich can read them; DQ, 19 Nov).
    # Pending or published companies with no website, pending first (#816;
    # verified ones too, PM 24 Nov: all 75 missing one were verified).
    # except: ids to leave out, dropped before the limit so they never crowd
    # out the rest.
    def organizations_without_website(limit: 50, except: [])
      Organization.where(verification_status: %w[pending verified]).where("COALESCE(website, '') = ''")
        .where.not(id: except.to_a)
        .order(Arel.sql("verification_status = 'pending' DESC"), :id).limit(limit).pluck(:id, :name)
    end

    # A company's website, or nil (a source only adds a missing one).
    def organization_website(id) = Organization.where(id:).pick(:website).presence

    # A company's published role keys (["data_center_offtaker"]).
    def role_keys(organization_id)
      OrganizationRole.joins(:role).where(organization_id:, verification_status: "verified").pluck("roles.key")
    end

    # Whether a company has a role with a source (pending or published), so
    # a new company reaches the owner with its category (#548). Reads only.
    def sourced_role?(organization_id) = sourced_role_ids([ organization_id ]).any?

    # Of these companies, the ones with a sourced role, in one query.
    def sourced_role_ids(organization_ids)
      OrganizationRole.where(organization_id: organization_ids, verification_status: %w[pending verified])
        .where(id: Evidence.where(subject_type: "OrganizationRole").select(:subject_id)).distinct.pluck(:organization_id).to_set
    end

    # A fact's evidence rows as [id, source_id, quote], so a caller can name
    # the one it added (#548's Undo). Reads only.
    def evidence_rows(type:, id:)
      raise ArgumentError, "not a fact type: #{type.inspect}" unless FACT_TYPES.include?(type.to_s)

      Evidence.where(subject_type: type.to_s, subject_id: id).order(:id).pluck(:id, :source_id, :quote)
    end

    # A fact's evidence, as Directory::EvidenceRef values.
    def evidence(type:, id:)
      raise ArgumentError, "not a fact type: #{type.inspect}" unless FACT_TYPES.include?(type.to_s)

      Evidence.where(subject_type: type.to_s, subject_id: id).order(:id).map { |row| EvidenceRef.from(row) }
    end

    # Whether anyone has an unresolved correction report (open or reviewed,
    # not closed) on the public page of a fact or, for a link, of either
    # end: a company's or a plant's page, query, fragment and format aside. Its
    # former addresses count too (a rename or a merge redirects them there),
    # unless another record now lives at one, since that page is the other
    # record's.
    def open_corrections?(type:, id:)
      raise ArgumentError, "not a fact type: #{type.inspect}" unless FACT_TYPES.include?(type.to_s)

      record = type.to_s.constantize.find_by(id:) or return false
      company = ->(organization) { addresses("companies", organization) }
      # A unit's own addresses redirect to its site's page, so a report filed
      # there (before it was grouped, say) is about it too.
      plant = ->(facility) { addresses("plants", facility) + (facility.parent ? addresses("plants", facility.parent) : []) }
      pages_of = lambda do |fact|
        case fact
        when nil then []
        when Organization then company.(fact)
        when Facility then plant.(fact)
        when Relationship then company.(fact.from_organization) + company.(fact.to_organization)
        when FacilityRelationship then company.(fact.organization) + plant.(fact.facility)
        # A deal term shows on the pages of the link (or company) it's under.
        when DealTerm then pages_of.(fact.link)
        else company.(fact.organization)
        end
      end
      pages = pages_of.(record)
      CorrectionReport.where(status: %w[open reviewed])
        # The page's own path: no query or fragment, no trailing slash and no
        # format (/companies/x/ and /companies/x.html are /companies/x).
        .where("regexp_replace(regexp_replace(split_part(split_part(page_path, '?', 1), '#', 1), '/+$', ''), '\\.[a-z]+$', '') IN (:pages)", pages:)
        .exists?
    end

    # A company's or a plant's public paths: today's, then its former ones
    # that no published record holds now. A merged company keeps its slug
    # on its unpublished row, and its address redirects to the survivor, so
    # only a published one wins the address (as the public pages decide).
    def addresses(prefix, record)
      former = record.former_slugs.pluck(:slug)
      former -= record.class.published.where(slug: former).pluck(:slug)
      [ record.slug, *former ].map { |slug| "/#{prefix}/#{slug}" }
    end
    private :addresses

    # How many public facts (any type) have evidence from these sources.
    def published_count_backed_by(source_ids:)
      return 0 if source_ids.empty?

      FACT_TYPES.sum do |type|
        type.constantize.published.where(id: Evidence.where(subject_type: type, source_id: source_ids).select(:subject_id)).count
      end
    end

    # Ids of every fact of one kind waiting for a decision, for counting.
    def pending_fact_ids(kind:)
      raise ArgumentError, "not a fact kind: #{kind.inspect}" unless FACT_KINDS.include?(kind.to_s)

      kind.to_s.camelize.constantize.pending.pluck(:id)
    end

    def pending_facts(kind:, after_id: nil, limit: 50)
      kind = kind.to_s
      raise ArgumentError, "not a fact kind: #{kind.inspect}" unless FACT_KINDS.include?(kind)

      model = kind.camelize.constantize
      scope = model.pending.order(:id).limit(limit).includes(*PENDING_INCLUDES.fetch(kind), :evidence)
      scope = scope.where("#{model.table_name}.id > ?", after_id) if after_id
      latest = latest_events(model.name, scope.map(&:id))

      scope.map do |record|
        PendingFactRef.new(type: model.name, id: record.id, kind:, attributes: pending_attributes(kind, record),
          evidence: record.evidence.sort_by(&:id).map { |item| EvidenceRef.from(item) },
          created_at: record.created_at, last_event: latest[record.id])
      end
    end

    PENDING_INCLUDES = {
      "organization" => [ :aliases ], "facility" => [ :parent, :technology ], "organization_role" => [ :organization, :role ],
      "organization_technology" => [ :organization, :technology ],
      "relationship" => [ :from_organization, :to_organization ], "facility_relationship" => [ :organization, :facility ],
      "deal_term" => [ :link ], "licensing_stage" => [ :organization, :facility ]
    }.freeze
    private_constant :PENDING_INCLUDES

    # Companies with an SEC CIK (#129), live ones only (a rejected or
    # unpublished company's filings aren't read), oldest first.
    def organizations_with_sec_cik
      Organization.where.not(sec_cik: nil).where.not(verification_status: Verifiable::CLOSED_STATUSES).order(:id)
        .map { |organization| SecFilerRef.from(organization) }
    end

    # Published companies with a website (#newsroom discovery), oldest first:
    # [[name, website]].
    def organizations_with_website
      Organization.where(verification_status: "verified").where.not(website: [ nil, "" ]).order(:id).pluck(:name, :website)
    end

    # The id of the company or plant that had this slug before a rename or merge, or nil.
    def former_slug_id(type:, slug:) = FormerSlug.where(sluggable_type: type.to_s, slug:).pick(:sluggable_id)

    # Ids of companies or plants by slug, in one query: { "terrapower" => 12 }.
    def ids_by_slug(type:, slugs:)
      raise ArgumentError, "not a company or plant: #{type.inspect}" unless %w[Organization Facility].include?(type.to_s)

      type.to_s.constantize.where(slug: slugs).pluck(:slug, :id).to_h
    end

    # The names (and aliases) of published companies and plants, to spot them
    # in a trade-press headline (#127): { "organization" => [...], "facility" => [...] }.
    def published_names
      {
        "organization" => Organization.published.pluck(:name) + OrganizationAlias.where(organization_id: Organization.published.select(:id)).pluck(:alias),
        "facility" => Facility.published.pluck(:name) + FacilityAlias.where(facility_id: Facility.published.select(:id)).pluck(:alias)
      }.transform_values { |names| names.compact.uniq }
    end

    # Whether a fact is public now, by its model's .published scope (a unit
    # under a closed site isn't, #104), so callers don't re-derive the rule.
    # Sources cited by evidence on any published fact (#510's link check), as a relation of ids.
    def published_source_ids
      FACT_TYPES.map { |type| Evidence.where(subject_type: type, subject_id: type.constantize.published.select(:id)).distinct.select(:source_id) }
        .reduce { |all, ids| all.or(ids) }
    end

    def published?(type:, id:)
      raise ArgumentError, "not a fact type: #{type.inspect}" unless FACT_TYPES.include?(type.to_s)

      type.to_s.constantize.published.exists?(id:)
    end

    # Whether a fact has any evidence (a source).
    def sourced?(type:, id:)
      raise ArgumentError, "not a fact type: #{type.inspect}" unless FACT_TYPES.include?(type.to_s)

      Evidence.exists?(subject_type: type.to_s, subject_id: id)
    end

    # Any fact's stored values, as FactWriter names them (string keys; link
    # ends as ids, plus the linked records' names), or nil. Lets a caller
    # compare a link's values, which fact_state doesn't carry.
    #
    #   Directory::Lookup.fact_attributes(type: "FacilityRelationship", id: 7)
    #   # => { "ownership_pct" => 45.7, "description" => "...", ... }
    def fact_attributes(type:, id:)
      raise ArgumentError, "not a fact type: #{type.inspect}" unless FACT_TYPES.include?(type.to_s)

      record = type.to_s.constantize.find_by(id:) or return
      pending_attributes(type.to_s.underscore, record).stringify_keys
    end

    # How a link reads to a person (VOICE.md's fixed verbs and words).
    LINK_VERBS = {
      "supplies" => "supplies", "invests_in" => "invests in", "funds" => "funds",
      "offtake_with" => "has an offtake agreement with", "subsidiary_of" => "is a subsidiary of", "co_owns" => "co-owns",
      "owns" => "owns", "operates" => "operates", "vendor_for" => "is a vendor for", "offtakes_from" => "offtakes from"
    }.freeze
    # What a company with each role is, in a sentence ("TerraPower is a reactor
    # developer"), in visitors' words. A role not listed reads "has the role …".
    ROLE_WORDS = {
      "fuel" => "a fuel supplier", "mining" => "a uranium miner", "conversion" => "a uranium converter",
      "enrichment" => "a uranium enricher", "fabrication" => "a fuel fabricator", "fuel_recycling" => "a nuclear fuel recycler",
      "reactor_vendor" => "a reactor developer", "reactor_services" => "a repair and services company",
      "utility" => "a utility", "operator" => "an operator", "data_center_offtaker" => "a power buyer",
      "coolant" => "a coolant supplier", "molten_salt" => "a molten salt coolant supplier",
      "water" => "a light water coolant supplier", "helium" => "a helium coolant supplier",
      "sodium" => "a sodium coolant supplier", "lead" => "a lead coolant supplier",
      "heavy_water" => "a heavy water supplier", "regulatory_consultant" => "a regulatory consultant",
      "venture_capital" => "a venture capital investor", "government_agency" => "a government agency",
      "national_lab" => "a national lab", "waste_decommissioning" => "a waste and decommissioning company",
      "components" => "a nuclear equipment manufacturer"
    }.freeze
    private_constant :LINK_VERBS, :ROLE_WORDS

    # The companies with a published "owns" link on this plant or unit
    # (#382), as ids.
    def published_owner_ids(facility_id:)
      FacilityRelationship.published.where(facility_id:, relationship_type: "owns").distinct.pluck(:organization_id)
    end

    # The check of the whole directory (#277), looked at now and not kept.
    def audit = DataAudit.look
    # The last nightly one, as lines of text.
    def last_audit_report = DataAudit.report

    # Any fact's current decision (Directory::FactStateRef), or nil.
    # The ids of these sites' units.
    def unit_ids(site_ids:) = Facility.where(parent_id: site_ids).ids

    # Of these facts of one type, the ids a person decided, in one query.
    # Whether a company or plant already goes by this name: its own name or
    # one of its aliases, compared as normalized (case, punctuation and legal
    # suffixes don't count).
    # A name as known_name? compares it (normalized), with no query.
    def normalized_name(type:, name:)
      { "Organization" => OrganizationAlias, "Facility" => FacilityAlias }.fetch(type.to_s).normalize(name)
    end

    def known_name?(type:, id:, name:)
      model, aliases = { "Organization" => [ Organization, OrganizationAlias ], "Facility" => [ Facility, FacilityAlias ] }.fetch(type.to_s) { return false }
      record = model.find_by(id:) or return false
      wanted = aliases.normalize(name)
      aliases.normalize(record.name) == wanted || record.aliases.exists?(normalized_alias: wanted)
    end

    def human_decided_ids(type:, ids:)
      raise ArgumentError, "not a fact type: #{type.inspect}" unless FACT_TYPES.include?(type.to_s)

      type.to_s.constantize.where(id: ids).where("verified_by LIKE 'human:%'").pluck(:id)
    end

    # Locks a fact's row until the surrounding transaction ends, so a check
    # made on it holds through a write (a bulk approval, #309).
    def lock_fact(type:, id:)
      raise ArgumentError, "not a fact type: #{type.inspect}" unless FACT_TYPES.include?(type.to_s)

      type.to_s.constantize.lock.find_by(id:)
      nil
    end

    # fact_state and fact_attributes for many facts of one type, in a few
    # queries (their linked records preloaded): { id => [state, attributes] }.
    # For a page that reads many facts at once, such as Tosin's inbox (#1008).
    def facts(type:, ids:)
      raise ArgumentError, "not a fact type: #{type.inspect}" unless FACT_TYPES.include?(type.to_s)

      model = type.to_s.constantize
      linked = FACT_LINKS.select { |name| model.reflect_on_association(name) }
      records = model.where(id: ids.uniq).includes(*linked).to_a
      # A deal term's label names its link's ends: preloaded too, per kind of link.
      records.filter_map { |record| record.link if record.respond_to?(:link) }.group_by(&:class).each do |link_model, links|
        ActiveRecord::Associations::Preloader.new(records: links, associations: FACT_LINKS.select { |name| link_model.reflect_on_association(name) }).call
      end
      records.to_h do |record|
        state = FactStateRef.new(type: type.to_s, id: record.id, name: fact_label(record),
          verification_status: record.verification_status, verified_by: record.verified_by, verified_at: record.verified_at)
        [ record.id, [ state, pending_attributes(type.to_s.underscore, record).stringify_keys ] ]
      end
    end

    # Companies or plants by id, as organization(id:) and facility(id:) give them, in one query (#1008).
    def refs(type:, ids:)
      case type.to_s
      when "Organization" then Organization.where(id: ids.uniq).to_h { |record| [ record.id, OrganizationRef.from(record) ] }
      when "Facility" then Facility.where(id: ids.uniq).to_h { |record| [ record.id, FacilityRef.from(record) ] }
      else raise ArgumentError, "not a company or plant: #{type.inspect}"
      end
    end

    # facility(eia_plant_id:) for many plant ids, in one query: { plant id => FacilityRef } (#1008).
    def sites_by_plant_id(plants)
      Facility.where(parent_id: nil, eia_plant_id: plants.filter_map { |plant| plant.to_s.strip.presence }.uniq).order(:id).to_a.group_by(&:eia_plant_id).transform_values { |records| FacilityRef.from(records.first) }
    end

    # organization(domain:) for many domains, in one query: { domain => OrganizationRef } (#1008).
    def organizations_by_domain(domains)
      Organization.where(domain: domains.compact.uniq).order(:id).to_a.group_by(&:domain).transform_values { |records| OrganizationRef.from(records.first) }
    end

    # What fact_label and pending_attributes read from a fact's linked records.
    FACT_LINKS = %i[aliases role technology organization facility from_organization to_organization parent link].freeze

    def fact_state(type:, id:)
      raise ArgumentError, "not a fact type: #{type.inspect}" unless FACT_TYPES.include?(type.to_s)

      record = type.to_s.constantize.find_by(id:) or return
      FactStateRef.new(type: type.to_s, id: record.id, name: fact_label(record),
        verification_status: record.verification_status, verified_by: record.verified_by, verified_at: record.verified_at)
    end

    # Pass exactly one of id, slug, name, site_name, nrc_docket or eia_plant_id.
    # name matches the facility's name (case-insensitive), or else one of its
    # aliases, compared after FacilityAlias.normalize ("Three Mile Island
    # Unit 1" finds Crane Clean Energy Center).
    # name is matched case-insensitively; names aren't unique, so the oldest
    # match wins. A live record wins over a rejected or unpublished one, by
    # name or alias, and a merged-away plant's name finds the one kept (#239).
    # A name only a closed record has still finds it, so it isn't proposed again.
    # site_name is the same, among sites only (top-level, no docket), so an
    # NRC unit of the same name doesn't hide the site.
    # eia_plant_id finds the site for that EIA plant (#121).
    def facility(id: nil, slug: nil, name: nil, site_name: nil, nrc_docket: nil, eia_plant_id: nil)
      scope =
        case one_of!(id:, slug:, name:, site_name:, nrc_docket:, eia_plant_id:)
        in [ :id, value ] then Facility.where(id: value)
        in [ :slug, value ] then Facility.where(slug: value)
        in [ :name | :site_name => key, value ]
          Facility.where(id: facility_id_by_name(value, key == :site_name ? Facility.where(parent_id: nil, nrc_docket: [ nil, "" ]) : Facility.all))
        in [ :nrc_docket, value ]
          # A blank docket must match nothing, not every facility without one.
          docket = value.to_s.strip.presence or return
          Facility.where(nrc_docket: docket)
        in [ :eia_plant_id, value ]
          plant = value.to_s.strip.presence or return
          Facility.where(parent_id: nil, eia_plant_id: plant)
        end

      record = scope.order(:id).first
      FacilityRef.from(record) if record
    end

    # The record a merged-away company or plant now lives in: its latest
    # unpublishing names where it was merged into, followed to the end of the
    # chain however long. nil when one along the way was taken off for another
    # reason, or the chain loops.
    # FactWriter has its own private copy for now: any edit to fact_writer.rb
    # runs the full re-seed on deploy (DeployData::Fingerprint), so its copy
    # goes in the next change that re-seeds anyway.
    def kept_after_merges(type:, id:)
      model = type.to_s.constantize
      visited = Set[id]
      loop do
        event = VerificationEvent.where(subject_type: type.to_s, subject_id: id, to_status: "unpublished").order(:id).last
        into = event&.context.to_h.dig("merged_into", "id") or return
        record = model.find_by(id: into) or return
        return record.id unless record.unpublished?
        return unless visited.add?(record.id)

        id = record.id
      end
    end

    # A plant name as the directory compares names ("Plant Vogtle" and
    # "PLANT VOGTLE" alike).
    def normalize_facility_name(name) = FacilityAlias.normalize(name.to_s)

    # A company name as the directory compares names: case, punctuation and
    # a legal ending aside ("Terrestrial Energy Inc." is "terrestrial energy").
    def normalize_organization_name(name) = OrganizationAlias.normalize(name.to_s)

    # Power plants with no EIA plant ID that aren't rejected or taken off:
    # top-level records (a site, or a one-unit plant kept as one record,
    # like Columbia), each as { id:, state:, site:, names: [name, *aliases] },
    # for a plant-level EIA file to find by name and state (#319). site:
    # false for a one-record plant with its NRC docket, which can't carry an
    # EIA plant ID (only a site can).
    def plants_without_eia_plant_id
      Facility.where(parent_id: nil, eia_plant_id: [ nil, "" ], facility_type: [ "power_reactor", nil ])
        .where.not(verification_status: %w[rejected unpublished]).includes(:aliases).order(:id)
        .map { |plant| { id: plant.id, state: plant.state, site: plant.nrc_docket.blank?, names: [ plant.name, *plant.aliases.map(&:alias) ] } }
    end

    # Words too common in this industry to tell two names apart.
    GENERIC_WORDS = %w[
      the of and a an
      nuclear energy power electric electricity generating generation generator station plant plants
      unit units site center centre facility facilities reactor reactors clean
      company co corp corporation inc incorporated llc lp llp ltd limited plc group holdings
      services service operating operations operator operators
      u s us united states american national
    ].to_set.freeze

    # Records whose names share a distinctive word with name, for spotting
    # likely duplicates that an exact lookup misses ("Vogtle 3" vs
    # "Plant Vogtle Units 3 & 4", "LaSalle 1" vs "La Salle"). Unit numbers and
    # generic words like "nuclear" or "station" don't count. Returns up to 10
    # refs; empty when name has no distinctive words.
    def similar_organizations(name)
      words = distinctive_words(name)
      return [] if words.empty?

      aliases = OrganizationAlias.where(similar_text_sql("organization_aliases.normalized_alias", words.size),
        *like_patterns(words)).includes(:organization)
      aliases.select { |a| similar_words?(words, distinctive_words(a.alias)) }
        .map(&:organization).uniq.first(10).map { |org| OrganizationRef.from(org) }
    end

    def similar_facilities(name)
      words = distinctive_words(name)
      return [] if words.empty?

      Facility.where(similar_text_sql("lower(facilities.name)", words.size), *like_patterns(words)).order(:id)
        .select { |facility| similar_words?(words, distinctive_words(facility.name)) }
        .first(10).map { |facility| FacilityRef.from(facility) }
    end

    # Words that name a legal entity or operating arm of a brand rather than
    # the brand itself, when they end a name: "Constellation Energy
    # Generation, LLC" and "Constellation Energy Corporation" are one brand.
    # Decision (Tosin, 2026-10-10): one company per brand.
    ENTITY_WORDS = %w[
      generation operating operations operator nuclear energy power usa us america americas
      holdings holding group international global services company co corp corporation inc incorporated
      llc lp llp ltd limited plc
    ].to_set.freeze
    # What a company does, as its name says, by trade: two names of one brand
    # never say different trades ("Standard Nuclear" isn't "Standard Power";
    # DQ, 29 Oct), while energy, power and generation are one ("Dominion
    # Generation" is Dominion Energy).
    TRADES = { "nuclear" => :nuclear, "energy" => :power, "power" => :power, "generation" => :power }.freeze
    # Shorter brand keys ("x" from "X-energy") match too much to trust.
    MIN_BRAND_KEY_LENGTH = 4
    # Brands that are their own company even though they look like an arm of
    # another (Tosin, 2026-10-10: Southern Nuclear stays separate from Southern
    # Company). Reducing a name stops here.
    OWN_BRANDS = [ "southern nuclear" ].to_set.freeze
    # Regions a utility brand names its operating companies after
    # ("Duke Energy Carolinas, LLC" is Duke Energy), plus legacy brands that
    # live on as an operating company's name: "progress" (Progress Energy,
    # now "Duke Energy Progress, LLC", is Duke Energy; Tosin, 2026-10-10).
    REGION_WORDS = %w[carolinas carolina florida midwest indiana ohio kentucky texas virginia progress].to_set.freeze
    # Entity words people say as part of a brand ("NextEra Energy", "Talen
    # Energy"): a new company's name keeps one of these right after the brand,
    # but not an operating arm after it ("NextEra Energy Nuclear").
    BRAND_TAIL_WORDS = %w[energy power].to_set.freeze

    # Organizations whose name or an alias is the same brand as name: equal
    # once trailing entity words, and a trailing plant or region name, are
    # dropped. More than one result means the brand is ambiguous (e.g. "Urenco"
    # and "Urenco USA" are both records).
    def same_brand_organizations(name, plants: plant_names)
      key = brand_key(name, plants:) or return []

      # A leading "the" isn't part of a brand, so "The Acme Company" is found too.
      prefix = ActiveRecord::Base.sanitize_sql_like(key)
      OrganizationAlias.where("organization_aliases.normalized_alias LIKE ? OR organization_aliases.normalized_alias LIKE ?",
        "#{prefix}%", "the #{prefix}%")
        .includes(:organization).select { |a| brand_key(a.alias, plants:) == key && same_trade?(name, a.alias) }
        .map(&:organization).uniq.first(10).map { |org| OrganizationRef.from(org) }
    end

    # "Constellation Energy Generation, LLC" => "constellation";
    # "NextEra Energy Seabrook, LLC" => "nextera" (Seabrook is a known plant);
    # "Duke Energy Carolinas, LLC" => "duke". nil when too short to trust.
    def brand_key(name, plants: plant_names)
      words = brand_words(name, plants)
      # Nothing but legal or operating words ("Nuclear Energy LLC") is no brand.
      return if words.all? { |word| ENTITY_WORDS.include?(word) }

      key = words.join(" ")
      key if key.delete(" ").length >= MIN_BRAND_KEY_LENGTH
    end

    # The brand part of a name as written, for naming a new company after its
    # brand (Tosin, 2026-10-10: the brand as people know it): "NextEra Energy
    # Point Beach, LLC" and "NextEra Energy Nuclear Seabrook, LLC" are both
    # "NextEra Energy". A brand the directory already has takes that
    # company's name. nil when only legal or operating words were dropped,
    # since the full name is then the company's own.
    def brand_name(name, plants: plant_names)
      # Only for a brand key we'd trust ("X-Energy Seabrook" reduces to "x": no).
      return unless brand_key(name, plants:)

      # Words are found in the name as written, so the brand keeps its own
      # spelling ("Sargent & Lundy", "Babcock-Wilcox"); "&" counts as "and"
      # only for finding the plant or region at the end.
      # Dotted initials are one word ("L.L. Bean" stays as written).
      text = name.to_s.sub(/\A\s*the\s+(?=\S+\s)/i, "")
      words = text.to_enum(:scan, /(?:[[:alpha:]]\.){2,}|[[:alnum:]]+|&/).map { [ Regexp.last_match[0], Regexp.last_match.end(0) ] }
      base = strip_entities(words.map { |word, _| word == "&" ? "and" : word.delete(".").downcase })
      place = place_words_at_end(base, plants) or return

      existing = same_brand_organizations(name, plants:)
      return existing.first.name if existing.one?

      before_place = base.first(base.size - place)
      keep = strip_entities(before_place).size
      keep += 1 if keep < before_place.size && BRAND_TAIL_WORDS.include?(before_place[keep])
      text[0, words[keep - 1].last].strip
    end

    # Ordinary words that start plant names ("Advanced Test Reactor", "White
    # Mesa Mill", "North Anna"): on its own, one of these isn't a plant's
    # name, so "Acme Advanced" and "Acme North" keep them. A distinctive first
    # word ("Palisades" of "Palisades Pioneer Units 1 & 2") is.
    ORDINARY_WORDS = %w[
      advanced white black green red blue gold silver crystal golden
      north south east west new upper lower lake river point fort mount port saint grand great little big old
      experimental research demonstration training test university college institute laboratory laboratories central
    ].to_set.freeze

    # Distinctive names of known plants ("seabrook", "point beach",
    # "palisades"), from the facility records, leaving out rejected ones: the
    # full distinctive name and its first two words (a one-word plant like
    # Palisades counts in full, but a longer name never gives a single word).
    # One query; read it once and pass it as plants: when checking many names.
    # owners: more company names to treat as owners, e.g. ones proposed in the
    # same match run, so the result doesn't depend on processing order.
    def plant_names(owners: [])
      # Plants are often named after their owner ("Urenco USA enrichment
      # facility", "Kairos Power Salt Production Facility"), so a short form
      # that starts a company's name isn't a plant name on its own.
      owner_forms = (OrganizationAlias.pluck(:normalized_alias) + owners.map { |name| OrganizationAlias.normalize(name) })
        .flat_map do |name|
          words = without_article(name.split)
          [ words.first, words.first(2).join(" ") ]
        end.to_set
      # The full distinctive name, its first two words ("point beach" from
      # "Point Beach Nuclear Plant"), and its first word alone when that is a
      # name in itself: five letters or more and not an ORDINARY_WORDS word.
      Facility.where.not(verification_status: "rejected").pluck(:name).flat_map do |name|
        words = distinctive_words(name).reject { |word| word.length < 3 }
        full = words.join(" ")
        two = words.first(2).join(" ") if words.size >= 2
        one = words.first if words.size >= 2 && words.first.length >= 5 && !ORDINARY_WORDS.include?(words.first)
        # A one-word name ("Palisades") is always the plant's own.
        [ (full unless words.size >= 2 && owner_forms.include?(full)),
          (two unless owner_forms.include?(two)), (one unless owner_forms.include?(one)) ]
      end.compact_blank.to_set
    end

    # NRC units (facilities with a docket) whose names best fit name, for
    # sources that name plants their own way ("Joseph M Farley" for NRC's
    # "Farley 1", "PSEG Hope Creek Generating Station" for "Hope Creek 1").
    # The units sharing the most distinctive words win, so "Wolf Creek" picks
    # Wolf Creek 1 over Hope Creek 1. Words under three letters don't count,
    # but two words run together do ("la salle" / "lasalle"). state breaks a
    # tie: among equally good fits, units in that state (or with no state
    # yet) are preferred, since NRC units no longer carry a state (EIA's is
    # used; Tosin, 2026-10-10).
    def facility_units(name:, state: nil)
      words = comparable_words(distinctive_words(name))
      return [] if words.empty?

      scored = Facility.where.not(nrc_docket: nil).order(:name).filter_map do |unit|
        shared = (comparable_words(distinctive_words(unit.name)) & words).size
        [ unit, shared ] if shared.positive?
      end
      best = scored.map(&:last).max or return []
      units = scored.select { |_, shared| shared == best }.map(&:first)
      if state.present?
        in_state = units.select { |unit| unit.state.blank? || unit.state.casecmp?(state) }
        units = in_state if in_state.any?
      end
      units.first(20).map { |unit| FacilityRef.from(unit) }
    end

    def distinctive_words(name)
      OrganizationAlias.normalize(name).split.reject { |word| GENERIC_WORDS.include?(word) || word.match?(/\A\d+\z/) }
    end

    private
      # The plant a name finds among these: its own name, then the names it
      # also goes by (#65), live records before closed ones (#239).
      def facility_id_by_name(name, among)
        own = among.where("lower(name) = ?", name.to_s.strip.downcase).order(:id)
        other = among.where(id: FacilityAlias.where(normalized_alias: FacilityAlias.normalize(name)).select(:facility_id)).order(:id)
        closed = { verification_status: Verifiable::CLOSED_STATUSES }
        live = own.where.not(closed).pick(:id) || other.where.not(closed).pick(:id)
        return live if live

        found = own.ids | other.ids
        # A merge can't always leave the old name as an alias: not one that differs from the kept
        # plant's only in punctuation, or that's also a unit's. The merge itself says where it went.
        # Only one live plant, still among these: with two, or none, the closed record goes to a person.
        kept = among.where.not(closed).where(id: found.filter_map { |id| kept_after_merges(type: "Facility", id:) }).ids
        kept.one? ? kept.first : found.first
      end

      # The fact's FactWriter attributes as stored (role and technology as
      # their keys), plus the names of the records it links.
      def pending_attributes(kind, record)
        names = FactWriter::KINDS.fetch(kind.to_sym)[:attributes] - %i[aliases role technology]
        values = names.to_h { |name| [ name, record.public_send(name) ] }
        values[:role] = record.role.key if kind == "organization_role"
        values[:aliases] = record.aliases.map(&:alias).sort if kind == "organization"
        values[:technology] = record.technology&.key if record.respond_to?(:technology)
        # A plant's licensing stage has no company, and a developer's no plant.
        values[:organization_name] = record.organization&.name if record.respond_to?(:organization)
        values[:facility_name] = record.facility&.name if %w[facility_relationship licensing_stage].include?(kind)
        if kind == "relationship"
          values[:from_organization_name] = record.from_organization.name
          values[:to_organization_name] = record.to_organization.name
        end
        values[:parent_name] = record.parent&.name if kind == "facility"
        values[:link_name] = fact_label(record.link) if kind == "deal_term" && record.link
        values
      end

      def latest_events(type, ids)
        # Only the newest event per fact (Postgres DISTINCT ON), not the whole history.
        VerificationEvent.where(subject_type: type, subject_id: ids)
          .select("DISTINCT ON (subject_id) verification_events.*").order(:subject_id, created_at: :desc, id: :desc)
          .index_by(&:subject_id).transform_values { |event| VerificationEventRef.from(event) }
      end

      # Dotted initials as one word ("L.L.C." => "LLC", "L.P." => "LP"), so legal
      # suffixes are recognized however they're punctuated.
      def without_article(words) = words.first == "the" && words.size > 1 ? words.drop(1) : words

      def join_initials(name) = name.to_s.gsub(/\b(?:[[:alpha:]]\.){2,}/) { |initials| initials.delete(".") }

      # Normalized words of the brand: legal and operating words dropped from
      # the end, then a trailing known plant or region name, then legal words
      # again. Stops at an OWN_BRANDS name.
      def brand_words(name, plants)
        # A leading "the" isn't part of a brand ("The Southern Company" is Southern).
        words = without_article(OrganizationAlias.normalize(join_initials(name)).split)
        words = strip_entities(words)
        place = place_words_at_end(words, plants)
        words = strip_entities(words.first(words.size - place)) if place
        words
      end

      # Both names say what the company does, and they don't share a word of it.
      def same_trade?(one, other)
        said = [ one, other ].map { |text| OrganizationAlias.normalize(text.to_s).split.filter_map { |word| TRADES[word] }.to_set }
        said.any?(&:empty?) || said.first.intersect?(said.last)
      end

      def strip_entities(words)
        words = words.dup
        words.pop while words.size > 1 && !OWN_BRANDS.include?(words.join(" ")) && ENTITY_WORDS.include?(words.last)
        words
      end

      # How many words at the end name a known plant or a region, leaving at
      # least one brand word; nil when none do.
      def place_words_at_end(words, plants)
        return if OWN_BRANDS.include?(words.join(" "))

        # Longest first, and always leaving at least one word of the brand.
        (words.size - 1).downto(1).find do |size|
          tail = words.last(size).join(" ")
          REGION_WORDS.include?(tail) || plants.include?(tail)
        end
      end

      # A record's name; a link is "the fact “TerraPower owns Plant Vogtle”",
      # in the words visitors use (VOICE.md), so it reads as a review note.
      def fact_label(record)
        statement =
          case record
          when Organization, Facility then return record.name
          when OrganizationRole
            phrase = ROLE_WORDS[record.role.key]
            phrase ? "#{record.organization.name} is #{phrase}" : "#{record.organization.name} has the role #{record.role.name}"
          when OrganizationTechnology then "#{record.organization.name} works on #{in_sentence(record.technology.name)}"
          when Relationship then "#{record.from_organization.name} #{LINK_VERBS.fetch(record.relationship_type)} #{record.to_organization.name}"
          when FacilityRelationship then "#{record.organization.name} #{LINK_VERBS.fetch(record.relationship_type)} #{record.facility.name}"
          # Its id (an award ID, an accession number) or round, so two terms under one link read apart.
          when DealTerm then return deal_term_label(record)
          # "Last Energy's pre-application on NRC docket 99902104" (#650).
          when LicensingStage
            owner = record.organization || record.facility
            return "#{owner&.name}'s #{record.stage.tr('_', '-')} on NRC docket #{record.nrc_docket}"
          end
        "the fact “#{statement}”"
      end

      # "X-energy's funding round 0001234567-24-000001", or "award DE-NE0009054
      # under the fact “U.S. Department of Energy funds X-energy”".
      def deal_term_label(term)
        kind = term.term_type.to_s.tr("_", " ")
        id = [ term.external_id, term.round ].compact_blank.first
        named = [ kind, id ].compact.join(" ")
        return "#{term.link.name}'s #{named}" if term.link.is_a?(Organization)

        term.link ? "#{named} under #{fact_label(term.link)}" : named
      end

      # A display name inside a sentence: lowercased, except acronyms ("SMR",
      # "HALEU") and words with capitals inside ("TRISO-X").
      def in_sentence(name)
        name.split.map { |word| word.match?(/\A[[:upper:]][[:lower:]]+\z/) ? word.downcase : word }.join(" ")
      end

      # The same leading distinctive word, which is usually the plant's or
      # company's own name ("Vogtle", "Susquehanna", "Southern"). Later words
      # tend to be places ("Hope Creek" vs "Lost Creek") and don't count. The
      # first two words run together count too ("la salle" and "lasalle").
      # Words under three letters only count as part of that pair, so
      # "La Crosse" isn't like "La Salle".
      def similar_words?(words, other)
        (leading(words) & leading(other)).any?
      end

      def comparable_words(words)
        (words.select { |word| word.length >= 3 } + words.each_cons(2).map(&:join)).uniq
      end

      def leading(words)
        [ (words.first if words.first.to_s.length >= 3), words.first(2).join ].compact.uniq
      end

      # Narrows the search in SQL; similar_words? makes the final call.
      def similar_text_sql(column, word_count)
        squashed = "regexp_replace(#{column}, '[^a-z0-9]', '', 'g')"
        ([ "#{column} LIKE ?" ] * word_count + [ "#{squashed} LIKE ?" ]).join(" OR ")
      end

      def like_patterns(words)
        [ *words, words.join ].map { |word| "%#{ActiveRecord::Base.sanitize_sql_like(word)}%" }
      end

      def one_of!(**options)
        given = options.compact
        raise ArgumentError, "pass exactly one of #{options.keys.join(", ")}" unless given.size == 1

        given.first
      end
  end
end
