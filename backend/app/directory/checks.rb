# The tags Data Quality defined for the directory's records (#238): status,
# industry group, quality flags, coverage gaps, source and who decided. One definition for
# two uses: the admin's Live filters and counts (#201), and the coming
# data_quality:audit report, so the screen and the nightly report never
# disagree.
#
# Each tag has a key (for URLs and code), a label (the screen's words), a
# group, a severity (flags only, 1 = most urgent) and, per kind of record it
# applies to, a query: a relation of that model's matching records.
#
#   Directory::Checks.find("no-operator").ids(Facility)   # => [12, 40, …]
#   Directory::Checks.in_group("flags")                   # => [Tag, …] by severity
module Directory::Checks
  Tag = Data.define(:key, :label, :group, :severity, :hint, :queries) do
    def applies_to?(model) = queries.key?(model.name)

    # Ids of this model's records with the tag ([] where it doesn't apply).
    def ids(model) = applies_to?(model) ? queries.fetch(model.name).call.pluck(:id) : []
  end

  GROUPS = { "status" => "Status", "group" => "Industry group", "flags" => "Flags", "gaps" => "Gaps", "source" => "Source", "decided" => "Decided by" }.freeze
  # Status is one choice; the other groups are several (OR within a group, AND across).
  SINGLE = %w[status].freeze

  # NRC and EIA re-confirm nightly; a web page or hand research is checked far less often (#241).
  NIGHTLY_KINDS = %w[nrc_reactor_list nrc_power_status nrc_decommissioning eia_generators eia_860m_index doe_isotope_sites nrc_uranium_recovery].freeze
  STALE_DAYS = { nightly: 14, other: 365 }.freeze

  OPEN = %w[new matched needs_review].freeze
  FACT_MODELS = [ Organization, Facility, Relationship, FacilityRelationship ].freeze

  class << self
    def all = @all ||= build.freeze
    def find(key) = all.find { |tag| tag.key == key }
    def in_group(group) = all.select { |tag| tag.group == group }.sort_by { |tag| [ tag.severity || 99, all.index(tag) ] }

    private
      def build
        status_tags + industry_group_tags + flag_tags + gap_tags + source_tags + decided_tags
      end

      # The same query for every fact model.
      def each_model(&query) = FACT_MODELS.to_h { |model| [ model.name, -> { query.call(model) } ] }

      def evidence(model) = Evidence.where(subject_type: model.name)
      def open_claims(model) = Candidate.where(status: OPEN, subject_type: model.name)

      def status_tags
        merged = ->(model) { VerificationEvent.where(subject_type: model.name, to_status: "unpublished").where("context ? 'merged_into'").select(:subject_id) }
        [
          Tag.new("live", "Live", "status", nil, "Visitors see it", each_model { |model| model.published }),
          Tag.new("hidden", "Hidden", "status", nil, "Approved, but what it hangs on is down",
            each_model { |model| model.verified.where.not(id: model.published.select(:id)) }),
          Tag.new("pending", "Pending", "status", nil, "Waiting for a decision", each_model { |model| model.where(verification_status: "pending") }),
          Tag.new("rejected", "Rejected", "status", nil, "Removed by a decision", each_model { |model| model.where(verification_status: "rejected") }),
          Tag.new("unpublished", "Unpublished", "status", nil, "Taken off by a person", each_model { |model| model.where(verification_status: "unpublished") }),
          Tag.new("merged", "Merged", "status", nil, "Merged into another record",
            each_model { |model| model.where(verification_status: "unpublished", id: merged.call(model)) })
        ]
      end

      # The groups visitors browse companies by (#281), as Bucket works them out:
      # a company can be in several, and only one that visitors see is in any.
      def industry_group_tags
        Category.buckets.map do |category|
          Tag.new(category.key, category.short_name, "group", nil, category.name, { "Organization" => -> { Organization.where(id: Bucket.organization_ids(category)) } })
        end
      end

      def flag_tags
        fresh = lambda do |model|
          checked = "COALESCE(evidence.last_confirmed_at, evidence.created_at)"
          evidence(model).joins(:source).where(
            "(sources.source_kind IN (:nightly) AND #{checked} > :nightly_since) OR (sources.source_kind NOT IN (:nightly) AND #{checked} > :other_since)",
            nightly: NIGHTLY_KINDS, nightly_since: STALE_DAYS[:nightly].days.ago, other_since: STALE_DAYS[:other].days.ago
          ).select(:subject_id)
        end
        domains = ->(model) { evidence(model).joins(:source).group(:subject_id).having("COUNT(DISTINCT COALESCE(sources.domain, sources.url)) = 1").select(:subject_id) }
        # A source's latest reading of a fact that kept a person's overruling
        # value (#240: "a person's decision stands"), so it still disagrees.
        # Only each source's latest claim counts, so an old conflict since
        # settled doesn't linger.
        overruled = lambda do |model|
          latest = Candidate.where(subject_type: model.name).where.not(subject_id: nil)
            .select("DISTINCT ON (candidates.source_id, candidates.subject_id) candidates.id").order("candidates.source_id, candidates.subject_id, candidates.id DESC")
          Candidate.where(id: latest, status: "confirmed").where("candidates.notes ILIKE ?", "%a person's decision stands%").select(:subject_id)
        end
        [
          Tag.new("no-quote", "No quote", "flags", 1, "Live, with no quote",
            each_model { |model| Directory::Checks::Quotes.missing(model) }),
          Tag.new("source-disagrees", "Source disagrees", "flags", 2, "A source says something else than a person decided",
            each_model { |model| model.where(id: open_claims(model).where("candidates.notes ILIKE 'human-verified %'").select(:subject_id)).or(model.where(id: overruled.call(model))) }),
          Tag.new("dropped-by-source", "Dropped by source", "flags", 3, "Its source no longer lists it",
            each_model { |model| model.where(id: open_claims(model).where(review_origin: "dropped").select(:subject_id)) }),
          Tag.new("stale", "Not re-checked", "flags", 4, "No source re-confirmed it in 14 days (NRC, EIA) or a year (web, research)",
            each_model { |model| model.where(id: evidence(model).select(:subject_id)).where.not(id: fresh.call(model)) }),
          Tag.new("single-source", "One source", "flags", 5, "Rests on one source",
            each_model { |model| model.where(id: domains.call(model)) }),
          Tag.new("in-review", "In review", "flags", 6, "A claim on it is waiting in Checks",
            each_model { |model| model.where(id: open_claims(model).select(:subject_id)) }),
          # The fact's own confidence, worked out from all its evidence (two
          # sources at 0.6 and 0.5 make 0.7), not any one source's.
          Tag.new("low-confidence", "Low confidence", "flags", 7, "Machine confidence under 0.7, not checked by a person",
            each_model do |model|
              model.where("#{model.table_name}.verified_by IS NULL OR #{model.table_name}.verified_by NOT LIKE 'human:%'")
                .where("#{model.table_name}.confidence < 0.7")
            end),
          *unquoted_tags,
          Tag.new("quote-on-role-only", "Quote on role only", "flags", 11, "No quote on the company, but a role, technology or link of its own has one",
            { "Organization" => -> { Directory::Checks::Quotes.on_role_only } }),
          *conflict_tags
        ]
      end

      # Records that can't all be right (#277).
      def conflict_tags
        conflicts = Directory::Checks::Conflicts
        [
          Tag.new("ineligible-source", "No source we can cite", "flags", 1, "Live, and every quote is from a source we never cite for it",
            each_model { |model| Directory::Checks::Quotes.ineligible(model) }),
          Tag.new("idle-all-year", "Idle all year", "flags", 3, "Marked operating, but at 0% power every day for a year in NRC's report",
            { "Facility" => -> { conflicts.idle_all_year } }),
          Tag.new("ownership-over-100", "Owners over 100%", "flags", 3, "Its current owners' shares add up to more than 100%",
            { "Facility" => -> { conflicts.over_owned } }),
          Tag.new("duplicate-site", "Same place twice", "flags", 3, "Another live plant has its EIA plant ID or is within 50 meters",
            { "Facility" => -> { conflicts.duplicate_sites } }),
          Tag.new("duplicate-company", "Same company twice", "flags", 3, "Another live company has the same name or website",
            { "Organization" => -> { conflicts.duplicate_companies } }),
          Tag.new("state-mismatch", "State differs", "flags", 3, "A reactor in another state than its site",
            { "Facility" => -> { conflicts.state_mismatch } }),
          Tag.new("possible-duplicate", "Possible duplicate", "flags", 4, "Its name starts with another live company's, and no link says how they relate",
            { "Organization" => -> { conflicts.possible_duplicate_companies } })
        ]
      end

      # A value the page shows under the key facts that none of the record's
      # own quotes states, by the rule the pages use (Directory::QuoteBacking,
      # #407): the page then leaves it out of its source line.
      def unquoted_tags
        backing = Directory::QuoteBacking
        unquoted = lambda do |scope, &stated|
          ids = scope.where(id: evidence(scope.model).select(:subject_id)).includes(:evidence)
            .reject { |record| stated.call(record, record.evidence.map(&:quote).compact) }.map(&:id)
          scope.model.where(id: ids)
        end
        sites = -> { Facility.published.where(verification_status: "verified", parent_id: nil).where("facilities.nrc_docket IS NOT NULL OR facilities.city IS NOT NULL OR facilities.state IS NOT NULL") }
        [
          Tag.new("unquoted-docket-place", "Docket or place unquoted", "flags", 8, "A plant's docket or place isn't in any of its own quotes",
            { "Facility" => lambda {
              unquoted.call(sites.call) do |site, quotes|
                (site.nrc_docket.blank? || backing.docket?(quotes, site.nrc_docket)) &&
                  ((site.city.blank? && site.state.blank?) || backing.place?(quotes, city: site.city, state: site.state))
              end
            } }),
          Tag.new("unquoted-hq", "HQ unquoted", "flags", 9, "A company's headquarters isn't in any of its own quotes",
            { "Organization" => lambda {
              unquoted.call(Organization.published.where("organizations.hq_city IS NOT NULL OR organizations.hq_state IS NOT NULL")) do |company, quotes|
                (company.hq_city.blank? && company.hq_state.blank?) || backing.place?(quotes, city: company.hq_city, state: company.hq_state)
              end
            } }),
          Tag.new("unquoted-legal-name", "Legal name unquoted", "flags", 10, "A company's legal name isn't in any of its own quotes",
            { "Organization" => lambda {
              unquoted.call(Organization.published.where.not(legal_name: nil)) do |company, quotes|
                company.legal_name.blank? || backing.contains?(quotes, company.legal_name)
              end
            } })
        ]
      end

      def gap_tags
        # Only links in effect today: an ended owner or operator, or one not
        # started yet, doesn't fill the gap, and successive owners aren't co-owners.
        current = -> { FacilityRelationship.published.where("facility_relationships.ended_on IS NULL OR facility_relationships.ended_on > :today", today: Date.current)
          .where("facility_relationships.started_on IS NULL OR facility_relationships.started_on <= :today", today: Date.current) }
        links = ->(type) { current.call.where(relationship_type: type) }
        # No live link of this type on the facility, its site or its units.
        without = lambda do |type|
          linked = links.call(type).select(:facility_id)
          Facility.where.not(id: linked).where("facilities.parent_id IS NULL OR facilities.parent_id NOT IN (?)", linked)
            .where.not(id: Facility.where(id: linked).where.not(parent_id: nil).select(:parent_id))
        end
        co_owned = -> { current.call.where(relationship_type: "owns").group(:facility_id).having("COUNT(*) >= 2").select(:facility_id) }
        [
          Tag.new("no-operator", "No operator", "gaps", nil, "An operating plant or reactor with no live operator",
            { "Facility" => -> { without.call("operates").operating } }),
          # Power plants only (DATA.md): a mine or enrichment plant is usually
          # owned by its operator and has no owns link, so it would sit here for good.
          Tag.new("no-owner", "No owner", "gaps", nil, "An operating power plant with no live owner",
            { "Facility" => -> { without.call("owns").operating.where(parent_id: nil, facility_type: "power_reactor") } }),
          # Reactors only: a fuel plant has an NRC docket too, but no megawatts. A research reactor's size is its
          # thermal power, never a capacity (DATA.md, section 4); NRC's page for one states no status, so a blank one counts.
          Tag.new("no-capacity", "No capacity", "gaps", nil, "An operating reactor with no capacity, or a research reactor with no thermal power",
            { "Facility" => lambda {
              docketed = Facility.where.not(nrc_docket: nil)
              docketed.where(facility_type: "power_reactor", status: "operating", capacity_mw: nil)
                .or(docketed.where(facility_type: "research_reactor", status: [ "operating", nil ], thermal_power_kw: nil))
            } }),
          Tag.new("no-location", "No location", "gaps", nil, "A plant or reactor with no coordinates or state",
            { "Facility" => -> { Facility.where(latitude: nil).or(Facility.where(longitude: nil)).or(Facility.where(state: nil)) } }),
          # Power reactors only: a research reactor or a fuel plant is one record with its own docket, never a unit.
          Tag.new("no-site", "No site", "gaps", nil, "A docketed power reactor not under a site",
            { "Facility" => -> { Facility.where(facility_type: "power_reactor", parent_id: nil).where.not(nrc_docket: nil) } }),
          Tag.new("no-category", "No category", "gaps", nil, "A company with no live role",
            { "Organization" => -> { Organization.where.not(id: OrganizationRole.published.select(:organization_id)) } }),
          Tag.new("no-links", "No links", "gaps", nil, "A company with no live plant link or deal",
            { "Organization" => lambda {
              Organization.where.not(id: FacilityRelationship.published.select(:organization_id))
                .where.not(id: Relationship.published.select(:from_organization_id)).where.not(id: Relationship.published.select(:to_organization_id))
            } }),
          Tag.new("no-share", "No share", "gaps", nil, "An owner of a co-owned plant with no ownership share",
            { "FacilityRelationship" => -> { FacilityRelationship.where(relationship_type: "owns", ownership_pct: nil, facility_id: co_owned.call) } })
        ]
      end

      def source_tags
        from_kinds = ->(kinds) { each_model { |model| model.where(id: evidence(model).joins(:source).where(sources: { source_kind: kinds }).select(:subject_id)) } }
        domains = ->(model) { evidence(model).joins(:source).group(:subject_id).having("COUNT(DISTINCT COALESCE(sources.domain, sources.url)) >= 2").select(:subject_id) }
        [
          Tag.new("nrc", "NRC", "source", nil, "Quoted from NRC", from_kinds.call(%w[nrc_reactor_list nrc_power_status nrc_decommissioning nrc_uranium_recovery nrc_vendor_inspections])),
          Tag.new("eia", "EIA", "source", nil, "Quoted from EIA-860M or EIA-860", from_kinds.call(%w[eia_generators eia_plants eia_owners])),
          Tag.new("doe", "USAspending", "source", nil, "Quoted from USAspending.gov", from_kinds.call(%w[usaspending_doe_awards])),
          Tag.new("web", "Web", "source", nil, "Quoted from a page the crawler found",
            each_model { |model| model.where(id: evidence(model).joins(:source).where(found_by: "crawler", sources: { source_kind: "web_page" }).select(:subject_id)) }),
          Tag.new("hand-research", "Research", "source", nil, "Quoted by a person",
            each_model { |model| model.where(id: evidence(model).where(found_by: "human").select(:subject_id)) }),
          Tag.new("multi-source", "2+ sources", "source", nil, "Two or more independent sources", each_model { |model| model.where(id: domains.call(model)) })
        ]
      end

      def decided_tags
        edited = ->(model) { VerificationEvent.where(subject_type: model.name).where("by LIKE 'human:%'").where("changed_values <> '{}'::jsonb").select(:subject_id) }
        [
          Tag.new("human-verified", "Person", "decided", nil, "A person approved it",
            each_model { |model| model.where("#{model.table_name}.verified_by LIKE 'human:%'") }),
          Tag.new("machine-verified", "Pipeline", "decided", nil, "Approved by the pipeline, not a person",
            each_model { |model| model.where("#{model.table_name}.verified_by LIKE 'agent:%'") }),
          Tag.new("human-edited", "Edited", "decided", nil, "A person changed a value", each_model { |model| model.where(id: edited.call(model)) })
        ]
      end
  end
end
