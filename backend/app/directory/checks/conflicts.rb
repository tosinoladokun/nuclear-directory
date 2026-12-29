# Records that can't all be right (#277), for Directory::Checks' tags: a
# reactor marked operating that made no power all year, owners adding up to
# more than 100%, one plant or company listed twice, a unit in another state
# than its site, and a fact resting only on sources we never cite. Each
# method returns a relation (or ids) of live records, by DATA.md section 6.
module Directory::Checks::Conflicts
  # Leads only (DATA.md section 5): they name a company, and never count as a source. The ANS Buyers Guide shares
  # ans.org with ANS's news, so it's told apart by its address.
  LEADS_ONLY = %w[linkedin.com smrintel.com globalenergymonitor.org gem.wiki world-nuclear.org gain.inl.gov].freeze
  BUYERS_GUIDE = "buyers-?guide".freeze
  # News, on top of the publishers SourceCatalog names: fine for most facts, never enough for a deal, investment or award.
  NEWS = %w[nucnet.org neimagazine.com utilitydive.com reuters.com bloomberg.com].freeze
  DEAL_TYPES = { "Relationship" => %w[offtake_with invests_in funds], "FacilityRelationship" => %w[offtakes_from] }.freeze

  # Two sites this close are one place.
  SAME_PLACE_METERS = 50
  METERS_PER_DEGREE = 111_320

  # NRC's daily power file covers 365 days. One missing more than a few of them can't show a whole idle year.
  YEAR_DAYS_NEEDED = 360

  # Words that say what kind of company it is, or that EIA and NRC shorten, so two spellings of one name compare alike.
  LEGAL_WORDS = %w[company co corporation corp incorporated inc llc ltd limited lp llp plc holdings group the].freeze
  SHORTENED = { "optg" => "operating", "nucl" => "nuclear", "elec" => "electric", "pwr" => "power", "gen" => "generating",
    "svcs" => "services", "coop" => "cooperative" }.freeze
  # A shorter name than this begins too many others to mean anything.
  BRAND_LENGTH = 4
  # Southern Company is "southern" once its legal words are off, and so begins Southern California Edison.
  NOT_A_BRAND = %w[american atlantic central eastern first general global international national northern pacific southern united western].freeze

  class << self
    # Live, quoted, and no quote is from a source we may cite for it.
    def ineligible_source(model)
      quoted = Evidence.where(subject_type: model.name).where("evidence.quote ~ '[^[:space:]]'").joins(:source)
      flagged = without(model, quoted, quoted.where.not(leads_only))
      types = DEAL_TYPES[model.name] or return flagged

      flagged.or(without(model, quoted, quoted.where.not(leads_only).where.not(on_hosts(news_hosts))).where(relationship_type: types))
    end

    # A plant whose current owners' shares add up to more than 100%.
    def over_owned
      today = Date.current
      shares = FacilityRelationship.published.where(relationship_type: "owns")
        .where("facility_relationships.ended_on IS NULL OR facility_relationships.ended_on > ?", today)
        .where("facility_relationships.started_on IS NULL OR facility_relationships.started_on <= ?", today)
      Facility.where(id: shares.group(:facility_id).having("SUM(facility_relationships.ownership_pct) > 100").select(:facility_id))
    end

    # Two live sites with one EIA plant ID, or within SAME_PLACE_METERS.
    def duplicate_sites
      sites = Facility.published.where(parent_id: nil).order(:id).pluck(:id, :eia_plant_id, :latitude, :longitude)
      by_plant = sites.select { |_, plant, _, _| plant.present? }.group_by(&:second).values.select(&:many?).flatten(1).map(&:first)
      placed = sites.filter_map { |id, _, lat, long| [ id, lat.to_f, long.to_f ] if lat && long }.sort_by(&:second)
      Facility.where(id: by_plant | near_each_other(placed))
    end

    # Live companies sharing a name, another name or a website. A subsidiary on its parent's website isn't a duplicate.
    def duplicate_companies
      related = linked_companies
      pairs = shared(company_names) + shared(company_hosts).reject { |pair| related.include?(pair.sort) }
      Organization.where(id: pairs.flatten.uniq)
    end

    # Live companies named as part of another ("Duke Energy Progress" and "Duke Energy"), with no link between the
    # two: another name for it, or a subsidiary to link.
    def possible_duplicate_companies
      names = company_names
      owners = names.flat_map { |id, all| all.map { |name| [ name, id ] } }.group_by(&:first).transform_values { |pairs| pairs.map(&:last).uniq }
      linked = linked_companies
      own = Organization.published.pluck(:id, :name).to_h { |id, name| [ id, comparable(name) ] }
      ids = own.filter_map do |id, name|
        words = name.split
        brands = (1...words.size).map { |count| words.first(count).join(" ") }.select { |brand| brand.length >= BRAND_LENGTH && NOT_A_BRAND.exclude?(brand) }
        id if brands.flat_map { |brand| owners.fetch(brand, []) }.any? { |other| other != id && linked.exclude?([ id, other ].sort) }
      end
      Organization.where(id: ids - duplicate_companies.ids)
    end

    # A live unit in another state than its site.
    def state_mismatch
      Facility.published.where.not(parent_id: nil).where.not(state: nil)
        .where("EXISTS (SELECT 1 FROM facilities sites WHERE sites.id = facilities.parent_id AND sites.state <> facilities.state)")
    end

    # A live reactor marked operating that NRC's daily report shows at 0% on every day of the last year (#296).
    def idle_all_year
      idle = idle_units
      return Facility.none if idle.empty?

      reactors = Facility.published.operating.where.not(nrc_docket: nil).includes(:aliases)
      Facility.where(id: reactors.select { |unit| [ unit.name, *unit.aliases.map(&:alias) ].any? { |name| idle.include?(unit_key(name)) } }.map(&:id))
    end

    # A company name as these checks compare it: punctuation, a state tag ("- (NC)"), legal words and EIA's and NRC's
    # short forms aside. Looser than OrganizationAlias.normalize, which decides what is the same company; this only
    # asks a person to look.
    def comparable(name)
      text = name.to_s.unicode_normalize(:nfkd).gsub(/\p{Mn}/, "").sub(/\s*\([A-Z]{2}\)\s*\z/, "").downcase
      words = text.gsub("&", " and ").gsub(/\bco-op\b/, "coop").gsub(/['’]/, "").gsub(/[^a-z0-9]+/, " ").split
      kept = words.map { |word| SHORTENED.fetch(word, word) } - LEGAL_WORDS
      (kept.presence || words).join(" ")
    end

    private
      # Live facts with a quote but none in `eligible`.
      def without(model, quoted, eligible)
        model.published.where(id: quoted.select(:subject_id)).where.not(id: eligible.select(:subject_id))
      end

      def leads_only
        "(#{on_hosts(LEADS_ONLY)} OR sources.url ~* '#{BUYERS_GUIDE}')"
      end

      def news_hosts = SourceCatalog::DOMAIN_GROUPS.select { |_, group| group == "news" }.keys | NEWS

      # The source's domain is one of these or under it.
      def on_hosts(hosts)
        pattern = "(^|\\.)(#{hosts.map { |host| Regexp.escape(host) }.join('|')})$"
        ActiveRecord::Base.sanitize_sql([ "COALESCE(sources.domain, '') ~* ?", pattern ])
      end

      # Sorted by latitude, so each site is compared only with those just north of it.
      def near_each_other(placed)
        placed.each_with_index.flat_map do |(id, lat, long), index|
          placed.drop(index + 1).take_while { |_, other, _| (other - lat) * METERS_PER_DEGREE <= SAME_PLACE_METERS }
            .select { |_, other_lat, other_long| meters(lat, long, other_lat, other_long) <= SAME_PLACE_METERS }
            .flat_map { |other, _, _| [ id, other ] }
        end.uniq
      end

      # Good to well under a meter at this distance.
      def meters(lat, long, other_lat, other_long)
        Math.hypot(other_lat - lat, (other_long - long) * Math.cos(lat * Math::PI / 180)) * METERS_PER_DEGREE
      end

      # { company id => its names as compared }, live companies only.
      def company_names
        companies = Organization.published.pluck(:id, :name, :legal_name)
        aliases = OrganizationAlias.where(organization_id: companies.map(&:first)).pluck(:organization_id, :alias).group_by(&:first)
        companies.to_h do |id, name, legal_name|
          [ id, [ name, legal_name, *aliases.fetch(id, []).map(&:last) ].compact_blank.map { |each| comparable(each) }.compact_blank.uniq ]
        end
      end

      # { company id => its sites' hosts }. A website that is a page deep in a site ("energy.gov/ne") is part of
      # somebody's site, not a site of its own, so it doesn't count.
      def company_hosts
        Organization.published.pluck(:id, :domain, :website).to_h do |id, domain, website|
          homepage = website if website.to_s.match?(%r{\A(?:https?://)?[^/?#]+/?\z}i)
          [ id, [ domain, homepage ].compact_blank.filter_map { |address| SourceType.host_of(address) }.uniq ]
        end
      end

      # Pairs of ids that have a value in common.
      def shared(values)
        values.flat_map { |id, all| all.map { |value| [ value, id ] } }.group_by(&:first).values.flat_map { |same| same.map(&:last).combination(2).to_a }
      end

      # Pairs of companies a live link already relates as parent and subsidiary, or owner and venture.
      def linked_companies
        Relationship.published.where(relationship_type: %w[subsidiary_of co_owns]).pluck(:from_organization_id, :to_organization_id).to_set(&:sort)
      end

      # Units at 0% on every day of a file that covers the year. Read again only when the file changes.
      def idle_units
        source = Source.where(source_kind: "nrc_power_status").without_content.order(fetched_at: :desc).first or return Set.new
        Rails.cache.fetch([ "nrc-idle-units", source.id, source.content_sha256 ]) { read_idle_units(source.content_text) }
      end

      # "10/9/2026 12:00:00 AM|Palisades|0", one line per unit per day. A unit counts only if every line of it was
      # readable and it has a line for the whole year: a missing or odd day is not a day at 0%.
      def read_idle_units(text)
        days = Hash.new { |hash, unit| hash[unit] = Set.new }
        running = Set.new
        text.to_s.each_line do |line|
          date, unit, power = line.chomp.split("|", 3).map { |part| part.to_s.strip }
          next if unit.blank?

          power == "0" ? days[unit] << date : running << unit
        end
        names = DataQuality::Plugins::NrcReactorList::STATUS_FILE_NAMES
        days.filter_map { |unit, dates| unit_key(names.fetch(unit, unit)) if running.exclude?(unit) && dates.size >= YEAR_DAYS_NEEDED }.to_set
      end

      # "D.C. Cook 1" and "DC Cook 1" alike.
      def unit_key(name) = DataQuality::Plugins::NrcReactorList.normalize(name.to_s)
  end
end
