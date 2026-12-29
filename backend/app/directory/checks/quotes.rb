# Which live records have no quote behind them, or none from a source we may cite (#277), for Directory::Checks' tags.
# A company's roles, technologies and funding rounds, and a link's deal terms, are facts of their own with no row on
# the Live screen, so one of them with no quote is counted on the company or link it belongs to. (A licensing stage
# isn't looked at: FactWriter refuses one with no NRC record.)
#
# A company is on the site through those and its links too, so (Data Quality, 28 Dec):
# - no quote (Highest): nothing about it is quoted; or its page has a description, which a role's quote doesn't
#   support, and the company itself has none; or a live role, technology or round of its own has none
# - quote on role only (Low): no description and no quote on the company, but a quoted live role, technology or link
module Directory::Checks::Quotes
  # Leads only (DATA.md section 5): they name a company, and never count as a source. The ANS Buyers Guide shares
  # ans.org with ANS's news, so it's told apart by its address.
  LEADS_ONLY = %w[linkedin.com smrintel.com globalenergymonitor.org gem.wiki world-nuclear.org gain.inl.gov].freeze
  ANS = %w[ans.org].freeze
  BUYERS_GUIDE = "buyers-?guide".freeze
  # News, on top of the publishers SourceCatalog names: fine for most facts, never enough for a deal, investment or award.
  NEWS = %w[nucnet.org neimagazine.com utilitydive.com reuters.com bloomberg.com].freeze
  DEAL_TYPES = { "Relationship" => %w[offtake_with invests_in funds], "FacilityRelationship" => %w[offtakes_from] }.freeze

  class << self
    def missing(model)
      unquoted = model.published.where.not(id: quoted(model))
      unquoted = unquoted.where.not(id: on_role_only.select(:id)) if model == Organization
      with_parts(model, unquoted) { |facts| unquoted_of(facts) }
    end

    def on_role_only
      companies = Organization.published.where.not(id: quoted(Organization)).where("organizations.description IS NULL OR organizations.description !~ '[^[:space:]]'")
      parts(Organization).each { |facts, owner| companies = companies.where.not(id: unquoted_of(facts).select(owner)) }
      quoted_facts.map { |ids| companies.where(id: ids) }.reduce(:or)
    end

    # Quoted, and no quote is from a source we may cite for it.
    def ineligible(model)
      with_parts(model, ineligible_of(model.published)) { |facts| ineligible_of(facts) }
    end

    private
      # The live facts counted on this model's records, each with the column that names the record.
      def parts(model)
        terms = [ DealTerm.published.where(link_type: model.name), :link_id ]
        case model.name
        when "Organization" then [ [ OrganizationRole.published, :organization_id ], [ OrganizationTechnology.published, :organization_id ], terms ]
        when "Relationship", "FacilityRelationship" then [ terms ]
        else []
        end
      end

      # `own`, and the live records one of whose parts the block picks.
      def with_parts(model, own)
        parts(model).reduce(model.published.where(id: own.select(:id))) do |found, (facts, owner)|
          found.or(model.published.where(id: yield(facts).select(owner)))
        end
      end

      # A quote of only spaces or newlines is no quote.
      def quotes(model) = Evidence.where(subject_type: model.name).where("evidence.quote ~ '[^[:space:]]'")
      def quoted(model) = quotes(model).select(:subject_id)
      def unquoted_of(facts) = facts.where.not(id: quoted(facts.klass))

      def ineligible_of(facts)
        eligible = quotes(facts.klass).joins(:source).where.not(leads_only)
        flagged = facts.where(id: quoted(facts.klass)).where.not(id: eligible.select(:subject_id))
        types = DEAL_TYPES[facts.klass.name]
        return flagged unless types || facts.klass == DealTerm

        deals = types ? facts.where(relationship_type: types) : facts
        no_news = eligible.where.not(on_hosts(news_hosts))
        facts.klass.where(id: flagged.select(:id)).or(facts.klass.where(id: deals.where(id: quoted(facts.klass)).where.not(id: no_news.select(:subject_id)).select(:id)))
      end

      # Company ids, one query per kind of fact whose quote shows the company belongs here.
      def quoted_facts
        live = ->(model) { model.published.where(id: quoted(model)) }
        [ *[ OrganizationRole, OrganizationTechnology, FacilityRelationship ].map { |model| live.call(model).select(:organization_id) },
          live.call(Relationship).select(:from_organization_id), live.call(Relationship).select(:to_organization_id) ]
      end

      def leads_only = "(#{on_hosts(LEADS_ONLY)} OR (#{on_hosts(ANS)} AND sources.url ~* '#{BUYERS_GUIDE}'))"
      def news_hosts = SourceCatalog::DOMAIN_GROUPS.select { |_, group| group == "news" }.keys | NEWS

      # The source's domain is one of these or under it.
      def on_hosts(hosts)
        ActiveRecord::Base.sanitize_sql([ "COALESCE(sources.domain, '') ~* ?", "(^|\\.)(#{hosts.map { |host| Regexp.escape(host) }.join('|')})$" ])
      end
  end
end
