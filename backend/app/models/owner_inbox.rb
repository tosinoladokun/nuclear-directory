# Tosin's inbox (#548, Design's spec on the issue): only what he decides.
# New companies and plants to create, new facts and deals to approve, and
# changes to something already there, each fact once (its copies from other
# pages decided with it). Everything else is Data Quality's to settle first
# (Review.inbox_kind "dq"), and a restatement has already confirmed itself.
class OwnerInbox
  # Everything he needs to do (Tosin, 26 Oct): what's new, and changes to
  # something already there.
  RECORDS = 200
  # New companies to create, at most this many a day (PM, 10 Nov; 20 from 24 Dec, Tosin): the rest wait for the next day,
  # best-sourced first. Plants aren't counted.
  CREATES_A_DAY = 20
  # The reason a No in Today is recorded with (a ticked one adds " (selected)").
  SAID_NO = "Said no in Today".freeze
  SECTIONS = %w[new_record new_fact change].freeze
  # changes: { field => [stored, stated] } for a change, else {}.
  Entry = Data.define(:kind, :item, :copy_ids, :checked, :changes) do
    def ids = [ item.candidate_id, *copy_ids ]
  end

  # The records the claims are about are read up front (#1008): one page asks about every waiting claim.
  def initialize(directory: DataQuality::PrefetchedDirectory.new)
    @directory = directory
    @companions = {}
  end

  # { [kind, …] => [candidate, …] }: each fact's copies together, newest first.
  def groups
    @groups ||= begin
      # Plus open claims Data Quality approved, which may have no checker verdict yet.
      approved = Candidate.where(status: DataQuality::Recommendations::OPEN, dq_recommendation: "approve").select(:id)
      waiting = Candidate.where(id: DataQuality::Review.check_ids(category: "all")).or(Candidate.where(id: approved))
        .where("candidates.payload->>'lead' IS DISTINCT FROM 'true'").where.not(id: own_enrich_findings).order(id: :desc).to_a
      # Their pages without the stored text (Infra, 1 Dec): a page's text is read only for a row whose quote is checked.
      Source.preload_light(waiting)
      @directory.prefetch(waiting) if @directory.respond_to?(:prefetch)
      actions = DataQuality::Review.live_actions(waiting.map(&:id))
      kind = ->(candidate) { DataQuality::Review.inbox_kind(candidate, directory: @directory, firsts:, actions:) }
      # A claim held for review by a source whose hold reads its text (Recommendations.source_hold?): sorted a slice of
      # those pages at a time, each slice's text let go after (Copilot); the rest without reading any page.
      kinds = DataQuality::QuoteCheck.map_with_holds(waiting, &kind)
      @kinds = kinds.transform_keys(&:id)
      @with_data_quality = waiting.select { |candidate| kinds[candidate] == "dq" }
      mine = without_declined(waiting.select { |candidate| SECTIONS.include?(kinds[candidate]) })
      # A new company's field claims (#760) are decided with its Create, not on their own.
      fields = DataQuality::FieldEvidence.fields_of(mine.select { |c| kinds[c] == "new_record" && c.kind_organization? }.map(&:id))
        .where.not(subject_id: nil).to_a.then { |claims| Source.preload_light(claims) }.group_by { |c| c.payload["field_of"].to_i }
      field_ids = fields.values.flatten.map(&:id).to_set
      # The quotes the field and companion checks below ask about, checked a slice of pages at a time (Copilot): only
      # claims those checks reach; no more than a slice of page text is held at once.
      DataQuality::QuoteCheck.check_all(fields.values.flatten.select { |f| f.status_matched? && f.ai_recommendation == "recommend_publish" } +
        mine.select { |c| c.dq_recommendation == "approve" && !field_ids.include?(c.id) })
      grouped = mine.reject { |candidate| field_ids.include?(candidate.id) }
        .group_by { |candidate| [ kinds[candidate], candidate.kind, candidate.subject_type, candidate.subject_id, candidate.payload.to_h.sort ] }
      # Only the fields checked against their own pages go with the Create; the rest wait (Review.approve_one rechecks).
      grouped = grouped.transform_values do |copies|
        copies + copies.flat_map { |copy| fields.fetch(copy.id, []).select { |f| DataQuality::FieldEvidence.rides_with_create?(f, copy.subject_id) } }
      end
      one_create_per_company(grouped)
    end
  end

  # How many facts wait for Data Quality before he can decide them, each once however many pages or nights state it:
  # said on the page, so an empty Today explains itself. Only what may still reach him (Data Quality, 28 Dec): not one
  # it said no to, one that changes no value, or one saying what was already turned down. Trade-press leads and his own
  # Enrich findings aren't among the claims read.
  def with_data_quality
    @facts_with_data_quality ||= begin
      groups
      open = @with_data_quality.reject do |claim|
        DataQuality::Recommendations.says_no?(claim) || (claim.subject_id && DataQuality::Review.no_value_change?(claim, directory: @directory))
      end
      turned_down = Candidate.where(id: open.map(&:id)).where(<<~SQL.squish).pluck(:id).to_set
        EXISTS (SELECT 1 FROM candidates said_no WHERE said_no.status = 'rejected' AND said_no.kind = candidates.kind AND said_no.payload = candidates.payload)
      SQL
      open.reject { |claim| turned_down.include?(claim.id) }
        .uniq { |claim| [ claim.kind, claim.subject_type, claim.subject_id, claim.payload.to_h.except(*DataQuality::FieldEvidence::KEYS).sort ] }.size
    end
  end

  # Findings of the owner's own Enrich clicks: shown on that company's Enrich page, where he decides them, not here.
  # The nightly gap fill's and Data Quality's batch findings stay in Today. The Enrich page's own rule picks them
  # (its company_pages sources, its SEC record, its found website), since its request.
  def own_enrich_findings
    Organization.where(enrich_requested_by: "owner").where.not(enrich_requested_at: nil).flat_map { |company| EnrichFindings.ids(company) }
  end

  # A claim's inbox kind, read with this page's prefetched records and Data Quality's actions (#1008):
  # the ones the page already sorted are reused.
  def kind_of(claim)
    read_kinds([ claim ])
    @kinds.fetch(claim.id)
  end

  # Reads the inbox kinds of these claims (e.g. the leads' claims, #1008) together, as the page's own are.
  def read_kinds(claims)
    groups
    rest = claims.reject { |claim| @kinds.key?(claim.id) }
    return if rest.empty?

    @directory.prefetch(rest) if @directory.respond_to?(:prefetch)
    actions = DataQuality::Review.live_actions(rest.map(&:id))
    rest.each { |claim| @kinds[claim.id] = DataQuality::Review.inbox_kind(claim, directory: @directory, firsts:, actions:) }
  end

  # Whether a company has a sourced role, read with the page's claims (#1008).
  def sourced_role?(organization_id) = @directory.sourced_role?(organization_id)

  def firsts = (@firsts ||= DataQuality::Review.first_batches)

  # How many facts wait for him, without building their rows (the nav badge).
  def size
    capped = groups.size - company_groups.size + company_groups.count { |_, copies| shown_companies.include?(copies.first.subject_id) }
    (@sections ? sections.values.sum(&:size) : capped) + records.size + TakeoffProposal.pending.count
  end

  # Pending companies and plants with no open claim (seeded, or a claim
  # decided since): his too, decided on the record itself.
  def records
    # The day's new-company claims come first; pending companies fill what's left of today's share.
    @records ||= pending_records("facility") + pending_records("organization").first(company_records_left)
  end

  # New companies he can still create today: CREATES_A_DAY less the ones he decided (created or said no) today.
  # The day is his, Pacific, as on the rest of Today: in UTC an evening's decisions used up the next day's share.
  def creates_left(now: Time.current)
    @creates_left ||= begin
      decided = VerificationEvent.where(subject_type: "Organization", from_status: "pending", to_status: %w[verified rejected],
        created_at: now.in_time_zone(Today::ZONE).all_day).where("verification_events.by LIKE 'human:%'").distinct.count(:subject_id)
      [ CREATES_A_DAY - decided, 0 ].max
    end
  end

  # New companies waiting beyond today's share.
  def companies_waiting = (ranked_companies.size - shown_companies.size) + (pending_company_count - company_records_left).clamp(0..)

  # Every pending company with a sourced role and no open claim, however many (not just the rows fetched).
  def pending_company_count = (@pending_company_count ||= pending_records("organization", limit: 10_000).size)
  def company_records_left = [ creates_left - shown_companies.size, 0 ].max

  # The new-company claim groups (a company's pages may give different fields, so a company can have several).
  def company_groups = groups.select { |(kind, candidate_kind, *), _| kind == "new_record" && candidate_kind == "organization" }

  # What makes a new company complete enough to Create without gaps (Data Quality, 10 Nov).
  COMPLETE = %w[website description hq_city].freeze

  # The new companies with open claims, by company: most complete first (website, description, HQ, on the
  # record or in its claims), then best-sourced (most distinct pages naming it), then newest.
  def ranked_companies
    @ranked_companies ||= begin
      # By the Create's company (its first claim), riders included: a role rider's subject is its OrganizationRole (Copilot).
      by_company = company_groups.group_by { |_, copies| copies.first.subject_id }.transform_values { |rows| rows.flat_map(&:last) }
      stored = Organization.where(id: by_company.keys).pluck(:id, *COMPLETE).to_h { |id, *values| [ id, COMPLETE.zip(values).to_h ] }
      complete = ->(id, claims) { COMPLETE.count { |field| stored.dig(id, field).present? || claims.any? { |c| c.payload[field].present? } } }
      by_company.sort_by { |id, claims| [ -complete.call(id, claims), -claims.map(&:source_id).uniq.size, -claims.map(&:id).max ] }.map(&:first)
    end
  end

  # Today's share of them.
  def shown_companies = (@shown_companies ||= ranked_companies.first(creates_left).to_set)

  # Up to `limit` pending records of a kind, paging past companies without a
  # sourced category (role; PM, 28 Oct) so they never hide eligible ones.
  # Roles are looked up per page, in one query.
  def pending_records(kind, limit: RECORDS)
    found = []
    after_id = nil
    loop do
      page = DataQuality::Review.pending_facts(kind:, after_id:, limit:, directory: @directory)
      if kind == "organization"
        with_role = @directory.sourced_role_ids(page.map(&:id))
        found.concat(page.select { |fact| with_role.include?(fact.id) && !declined_companies.include?(fact.id) })
      else
        found.concat(page)
      end
      break if found.size >= limit || page.size < limit

      after_id = page.last.id
    end
    found.first(limit)
  end

  # Pending companies he said No to (PSStech, Studsvik): a No in Today on any company claim of theirs declines the
  # company, whichever claim it was, and nothing about it comes back to him, however many claims are still open.
  # Undone, the No no longer counts; so does one a person reopened a claim of the company after.
  def declined_companies
    @declined_companies ||= begin
      said_no = Candidate.where(kind: "organization", subject_type: "Organization", status: "rejected")
        .where("reviewed_by LIKE 'human:%' AND notes LIKE ?", "#{SAID_NO}%")
        .where(subject_id: Organization.where(verification_status: "pending").select(:id)).group(:subject_id).maximum(:reviewed_at)
      said_no.reject! { |id, at| reopened_since?(id, at) }
      said_no.keys.to_set
    end
  end

  # Whether a person reopened a claim of the company after `time`.
  def reopened_since?(company_id, time)
    latest = reopened_companies[company_id] or return false

    time.nil? || latest > time
  end

  # { company id => when a claim of it was last reopened }.
  def reopened_companies
    @reopened_companies ||= Candidate.where("jsonb_array_length(reopenings) > 0").pluck(:subject_type, :subject_id, :reopenings)
      .each_with_object({}) do |(type, subject_id, reopenings), latest|
        reopenings.each do |one|
          at = Time.iso8601(one["at"])
          (one["company_ids"] || [ (subject_id if type == "Organization") ].compact).each do |company|
            latest[company] = at if latest[company].nil? || at > latest[company]
          end
        end
      end
  end

  # { "new_record" => [Entry, …], … }, newest first.
  def sections
    @sections ||= begin
      items = DataQuality::Review.items(groups.values.map { |copies| copies.first.id }, directory: @directory).index_by(&:candidate_id)
      entries = groups.filter_map do |(kind, *), copies|
        item = items[copies.first.id] or next
        changes = kind == "change" ? changes_of(copies.first) : {}
        Entry.new(kind:, item:, copy_ids: copies.drop(1).map(&:id), checked: nil, changes:)
      end
      by_section = SECTIONS.index_with { |section| entries.select { |entry| entry.kind == section } }
      by_section["new_record"] = todays_share(by_section["new_record"])
      # Checked only for the rows shown (Infra, 1 Dec): a check reads the claim's page; companies beyond today's share wait.
      claims = claims_by_id
      DataQuality::QuoteCheck.check_all(by_section.values.flatten.filter_map { |entry| claims[entry.item.candidate_id] }.select { |c| c.dq_recommendation == "approve" })
      by_section.transform_values { |rows| rows.map { |entry| entry.with(checked: checked?(claims.fetch(entry.item.candidate_id))) } }
    end
  end

  def checked = checkable.select(&:checked)

  # The card (#1065) each new company's entry shows instead of a row, by the entry's claim id. Their claims are read at once.
  def cards
    @cards ||= begin
      claims = claims_by_id
      entries = sections["new_record"].filter_map do |entry|
        claim = claims[entry.item.candidate_id]
        [ entry.item.candidate_id, claim.subject_id ] if claim&.kind_organization? && claim.subject_type == "Organization"
      end
      companies = Organization.where(id: entries.map(&:last), verification_status: "pending").index_by(&:id)
      open = CompanyCard.open_claims(companies.keys)
      # Each field claim's quote is checked before its card reads it, a slice of pages at a time, so no page's text
      # stays in memory for the request (Infra, #1070; the 1 Dec out-of-memory).
      DataQuality::QuoteCheck.check_all(open.values.flatten.select { |c| c.payload["field_of"].present? && c.status_matched? && c.ai_recommendation == "recommend_publish" })
      built = entries.filter_map { |id, company_id| [ id, CompanyCard.new(companies[company_id], open[company_id], directory: @directory) ] if companies[company_id] && open[company_id] }
      # Unchecked field claims alone are no card: their row stays an ordinary one (Infra, #1070).
      built.select { |_, card| card.claims.any? }.to_h
    end
  end

  # What "Yes to all" takes: each checked fact's first copy as Data Quality's
  # call on it, for Recommendations.accept (rechecked under its locks).
  def checked_items
    claims = claims_by_id
    checked.map do |entry|
      candidate = claims[entry.item.candidate_id] || Candidate.find(entry.item.candidate_id)
      DataQuality::Recommendations::Item.new(candidate_id: candidate.id, call: candidate.dq_recommendation, reason: candidate.dq_reason,
        snapshot: candidate.dq_payload_sha256, claim: nil, subject_type: candidate.subject_type, subject_id: candidate.subject_id, why: nil, waiting: true)
    end
  end
  # The claims on the page, already read for its groups, by id (#1008): a row's copies and riders without a query each.
  def claims_by_id = (@claims_by_id ||= groups.values.flatten.index_by(&:id))

  # A row's other claims, in id order.
  def copies_of(entry) = claims_by_id.values_at(*entry.copy_ids).compact.sort_by(&:id)

  # Data Quality's name proposal a Create row is created under (#1000), as AdminHelper#proposed_name_claim picks it,
  # for every row at once (#1008): only a proposal still on the company it was proposed for, the last by id.
  def proposed_name_claim(entry) = name_proposals.dig(entry.item.candidate_id, :named)

  # A row's name proposals that approval only adds as another name (moved off their company by a merge, #1019), one
  # per name, as AdminHelper#alias_only_names picks them, for every row at once (#1008).
  def alias_only_names(entry) = name_proposals.dig(entry.item.candidate_id, :aliases) || []

  # { row's claim id => { named:, aliases: } } for every Create row, from one query for Data Quality's proposal actions.
  def name_proposals
    @name_proposals ||= begin
      rows = sections["new_record"]
      targets = DqAction.where(candidate_id: rows.flat_map(&:ids), action: "propose_fields", target_type: "Organization").pluck(:candidate_id, :target_id).to_h
      rows.to_h do |row|
        proposals = claims_by_id.values_at(*row.ids).compact
          .select { |claim| claim.kind_organization? && claim.payload.to_h.key?(DataQuality::DirectoryClient::REPLACES) && targets.key?(claim.id) }
        live, moved = proposals.partition { |claim| claim.subject_type == "Organization" && targets[claim.id] == claim.subject_id }
        [ row.item.candidate_id, { named: live.max_by(&:id), aliases: moved.sort_by(&:id).uniq { |claim| claim.payload["name"] } } ]
      end
    end
  end

  # A pending company's other checked claims shown with its Create (one Create per company), by the Create's claim id.
  def companions_of(candidate_ids)
    groups
    candidate_ids.flat_map { |id| @companions.fetch(id, []) }
  end

  # Whether a company's other claim goes with its Create: Data Quality approved this very payload (only its approve,
  # never the verifier's alone, and never one it said no to: DQ, 12 Nov); its quote still in its page; nothing contradicts it. Checked again when it's decided.
  # company: the claim's company when the caller already has it (batched; Infra).
  def self.rides_along?(claim, company_id, company: company_of(claim))
    company == company_id && claim.status.in?(%w[new matched needs_review]) &&
      claim.dq_recommendation == "approve" && DataQuality::Recommendations.current?(claim) &&
      !DataQuality::Review.contradicted?(claim) && quote_in_source?(claim)
  end

  # The company a claim is on: its subject, or a role claim's company (#811: the role rides with the Create).
  def self.company_of(claim)
    return claim.subject_id if claim.subject_type == "Organization"

    companies_of([ claim ])[claim.id]
  end

  # { claim id => company id } for many claims, one query for their roles' companies.
  def self.companies_of(claims)
    roles = OrganizationRole.where(id: claims.select { |claim| claim.subject_type == "OrganizationRole" }.map(&:subject_id)).pluck(:id, :organization_id).to_h
    claims.to_h do |claim|
      [ claim.id, claim.subject_type == "Organization" ? claim.subject_id : (roles[claim.subject_id] if claim.subject_type == "OrganizationRole") ]
    end
  end

  # Every company a claim is a claim of, as without_declined reads it: both ends of a link, and a deal term's
  # link. A reopening records them (Review.reopen).
  def self.companies_behind(claim)
    id = claim.subject_id
    case claim.subject_type
    when "Organization" then [ id ]
    when "OrganizationRole", "OrganizationTechnology", "FacilityRelationship", "LicensingStage"
      claim.subject_type.constantize.where(id:).pluck(:organization_id)
    when "Relationship" then Relationship.where(id:).pluck(:from_organization_id, :to_organization_id).flatten
    when "DealTerm"
      term = DealTerm.find_by(id:) or return []
      return [ term.link_id ] if term.link_type == "Organization"

      companies_behind(Candidate.new(subject_type: term.link_type, subject_id: term.link_id))
    else []
    end.compact
  end

  # Judged for a bulk Yes (#777): Data Quality's own approve, still current, never contradicted, its quote still in its
  # page. Yes to all and Approve selected take only these; anything else is decided on its own row.
  # An operator change (#930) or a new owner's share is never ticked: Tosin decides each on its own.
  def self.judged?(candidate)
    candidate.dq_recommendation == "approve" && DataQuality::Recommendations.current?(candidate) &&
      !DataQuality::Review.contradicted?(candidate) && quote_in_source?(candidate) &&
      !DataQuality::Review.operator_change?(candidate) && !DataQuality::Review.share_change?(candidate)
  end

  # Its quote still in its page, without reading a large page in (DataQuality::QuoteCheck).
  def self.quote_in_source?(candidate) = DataQuality::QuoteCheck.in_source?(candidate)

  # What "Yes to all" was shown: its items, and the field claims (#760) and companions going with them, as they were.
  def yes_all_fingerprint
    ids = checked_items.map(&:candidate_id)
    fields = DataQuality::FieldEvidence.fields_of(ids).or(Candidate.where(id: companions_of(ids))).order(:id)
      .map { |f| [ f.id, f.status, f.subject_id, f.payload, f.quote, f.ai_recommendation ] }
    Digest::SHA256.hexdigest([ DataQuality::Recommendations.fingerprint(checked_items), fields ].to_json)
  end

  # New records and facts, and changes that only fill blanks (#676).
  # Never a company's card (#1065): its values are picked there, so it's decided there.
  def checkable
    rows = sections.values_at("new_record", "new_fact").flatten.reject { |entry| cards.key?(entry.item.candidate_id) }
    rows + sections["change"].select { |entry| entry.changes.present? && entry.changes.values.all? { |(stored, _)| stored.blank? } }
  end

  # Decisions a person made in the last week, newest first.
  def recent(limit: 50)
    Candidate.where(status: %w[merged rejected], reviewed_at: 7.days.ago..).where("reviewed_by LIKE 'human:%'")
      .order(reviewed_at: :desc).limit(limit).to_a.then { |claims| Source.preload_light(claims) }
  end

  CREATED_TYPES = { "Organization" => Organization, "Facility" => Facility }.freeze

  # The name each created company or plant has now, for Recently decided: a name Data Quality
  # proposed (#1000) may have replaced the crawler's spelling in the Create's payload (#1025).
  # One query per type, not one per row. { candidate id => name }
  def created_names(claims)
    creates = claims.select { |claim| claim.status_merged? && claim.proposed_subject && claim.subject_id && CREATED_TYPES.key?(claim.subject_type) }
    names = creates.group_by(&:subject_type).to_h { |type, group| [ type, CREATED_TYPES.fetch(type).where(id: group.map(&:subject_id)).pluck(:id, :name).to_h ] }
    creates.to_h { |claim| [ claim.id, names.dig(claim.subject_type, claim.subject_id) ] }.compact
  end

  private
    # A pending company is one Create (Data Quality, 11 Nov): its other claims (a website, a description, a
    # role from its own page) go with that row, not as Creates of their own. Those checked (the checker agreed
    # or Data Quality approved, quote still in its page, not contradicted) ride along; the rest wait.
    def one_create_per_company(grouped)
      creates = grouped.select { |(kind, candidate_kind, *), _| kind == "new_record" && candidate_kind == "organization" }
      by_company = creates.group_by { |_, copies| copies.first.subject_id }
      # A role from its own page goes with the Create too (#811 end-to-end test: it was a row of its own).
      # Its technologies too: the company's card shows every fact about it (#1065).
      role_rows = grouped.select { |(_, candidate_kind, subject_type), _| [ %w[organization_role OrganizationRole], %w[organization_technology OrganizationTechnology] ].include?([ candidate_kind, subject_type ]) }
      owners = %w[OrganizationRole OrganizationTechnology].index_with do |type|
        type.constantize.where(id: role_rows.keys.filter_map { |key| key[3] if key[2] == type }).pluck(:id, :organization_id).to_h
      end
      role_rows.each do |key, copies|
        company_id = owners[key[2]][key[3]]
        by_company[company_id] << [ key, copies ] if by_company.key?(company_id)
      end
      # He said No to the company (its proposing claim is rejected): what's left on it stays with Data Quality.
      declined = Candidate.where(subject_type: "Organization", subject_id: by_company.keys, proposed_subject: true, status: "rejected")
        .group(:subject_id).maximum(:reviewed_at).reject { |id, at| reopened_since?(id, at) }.keys
      by_company.each do |company_id, rows|
        # Only a company row can be the Create: a newly proposed role never takes its place (Copilot).
        primary = rows.find { |(_, candidate_kind), copies| candidate_kind == "organization" && copies.any?(&:proposed_subject) }
        if primary.nil? && declined.include?(company_id)
          rows.each { |key, _| grouped.delete(key) }
          next
        end
        next if rows.size < 2

        primary ||= rows.select { |(_, candidate_kind), _| candidate_kind == "organization" }.min_by { |_, copies| copies.map(&:id).min }
        (rows - [ primary ]).each do |key, copies|
          grouped.delete(key)
          riders = copies.select { |claim| self.class.rides_along?(claim, company_id, company: owners[key[2]] ? owners[key[2]][key[3]] : claim.subject_id) }
          primary.last.concat(riders)
          (@companions[primary.last.first.id] ||= []).concat(riders.map(&:id))
        end
      end
      grouped
    end

    # Claims without those about a declined company: its own, its roles and technologies, its links, their deal
    # terms, its licensing stages, and any news that mentions it.
    def without_declined(claims)
      return claims if declined_companies.empty?

      ids = claims.group_by(&:subject_type).transform_values { |group| group.map(&:subject_id) }
      declined = declined_companies.to_a
      links = Relationship.where(from_organization_id: declined).or(Relationship.where(to_organization_id: declined))
      facility_links = FacilityRelationship.where(organization_id: declined)
      about = {
        "Organization" => declined,
        "OrganizationRole" => OrganizationRole.where(id: ids["OrganizationRole"], organization_id: declined).pluck(:id),
        "OrganizationTechnology" => OrganizationTechnology.where(id: ids["OrganizationTechnology"], organization_id: declined).pluck(:id),
        "Relationship" => links.where(id: ids["Relationship"]).pluck(:id),
        "FacilityRelationship" => facility_links.where(id: ids["FacilityRelationship"]).pluck(:id),
        "DealTerm" => DealTerm.where(id: ids["DealTerm"]).merge(DealTerm.where(link_type: "Organization", link_id: declined)
          .or(DealTerm.where(link_type: "Relationship", link_id: links.select(:id)))
          .or(DealTerm.where(link_type: "FacilityRelationship", link_id: facility_links.select(:id)))).pluck(:id),
        "LicensingStage" => LicensingStage.where(id: ids["LicensingStage"], organization_id: declined).pluck(:id)
      }.transform_values(&:to_set)
      claims.reject { |claim| about[claim.subject_type]&.include?(claim.subject_id) || mentions_any?(claim, declined_companies) }
    end

    # A news claim is attached to the first record it names; its payload lists them all (Match#match_news).
    def mentions_any?(claim, companies)
      claim.kind == "news_item" && Array(claim.payload["mentions"]).any? { |type, id| type == "Organization" && companies.include?(id) }
    end

    # Today's share of new companies, best-sourced first (most pages naming it), then newest; plants all.
    def todays_share(new_records)
      subject = company_groups.to_h { |_, copies| [ copies.first.id, copies.first.subject_id ] }
      order = ranked_companies.each_with_index.to_h
      new_records.reject { |entry| (id = subject[entry.item.candidate_id]) && !shown_companies.include?(id) }
        .sort_by.with_index { |entry, i| [ order.fetch(subject[entry.item.candidate_id], order.size), i ] }
    end

    # Data Quality said approve, and the claim is still as it looked at it.
    def changes_of(candidate)
      record = @directory.fact(type: candidate.subject_type, id: candidate.subject_id) or return {}
      changes = DataQuality::Differences.changes(candidate, record, directory: @directory).to_h
      # A unit joining its site is a change too, though no field says so.
      if candidate.kind == "facility" && (site_id = @directory.site_for_unit(candidate))
        changes["parent_name"] = [ nil, @directory.fact(type: "Facility", id: site_id)&.name ]
      end
      changes
    end

    # Data Quality's own approve, still current, counts for "Yes to all N"
    # even where the checker doubted (PM, 27 Oct); the row shows both. Never
    # a claim the checker contradicted with a different value, and only while
    # its quote is still in the source, as Accept checks.
    def checked?(candidate) = self.class.judged?(candidate)

    def quote_in_source?(candidate) = self.class.quote_in_source?(candidate)
end
