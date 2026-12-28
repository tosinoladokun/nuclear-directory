# The open findings a company's latest Enrich request made: what its Enrich page lists, and, for the owner's own
# clicks, what stays off Today (#1082). Pages read for it (#534), older pages on its domain read for no one in
# particular, its SEC record, and the website claim from the search for its site (#1084).
module EnrichFindings
  def self.ids(company)
    domain = company.domain.presence
    # Pages read for it (#534), and older pages on its domain read for no one in particular.
    pages = Source.where(source_kind: Admin::RecordEnrichController::SOURCE_KIND, enrich_organization_id: company.id)
    pages = pages.or(Source.where(source_kind: Admin::RecordEnrichController::SOURCE_KIND, enrich_organization_id: nil, domain: [ domain, "www.#{domain}" ])) if domain
    # Its SEC record too (part 3), when it has a CIK.
    pages = pages.or(Source.where(source_kind: Admin::RecordEnrichController::SOURCE_KIND, url: format(DataQuality::Plugins::CompanyPages::EDGAR, company.sec_cik.to_i))) if company.sec_cik.present?
    # Only what this request found (since it was asked); older findings stay in Checks.
    # A trade-press lead (#127) waits for Data Quality, never here.
    # A "no longer listed" flag (review_origin dropped) is decided in Checks, with its reason.
    scope = Candidate.where(source: pages, status: %w[new matched needs_review]).where("candidates.payload->>'lead' IS DISTINCT FROM 'true'")
      .where("candidates.review_origin IS DISTINCT FROM 'dropped'")
    # Its website claim from the search for its site (#1084): the finder's page was made for this company, whatever name it uses.
    found_site = Candidate.where(source: Source.where(source_kind: "lead_finder", enrich_organization_id: company.id), kind: "organization",
      status: %w[new matched needs_review]).where("candidates.payload->>'website' IS NOT NULL")
    scope = scope.where(created_at: company.enrich_requested_at..) if company.enrich_requested_at
    found_site = found_site.where(created_at: company.enrich_requested_at..) if company.enrich_requested_at
    # Only findings about it: a shared page may still hold another company's.
    scope = scope.where(<<~SQL.squish, name: company.name)
      :name IN (candidates.payload->>'name', candidates.payload->'organization'->>'name',
        candidates.payload->'from_organization'->>'name', candidates.payload->'to_organization'->>'name')
    SQL
    ids = (scope.ids + found_site.ids).uniq
    # A description that doesn't say the company's nuclear work is Data Quality's first (Tosin, 27 Dec).
    held = Candidate.where(id: ids, kind: "organization").where("candidates.payload->>'description' IS NOT NULL").select { |claim| DataQuality::NuclearWork.held?(claim) }
    (ids - held.map(&:id)).sort
  end

  # The findings in the order the Enrich page lists them (#1030): findings that state the same fact sit together,
  # the company's own page and the official record before news and third-party pages.
  def self.ordered(items, company)
    SourceType.order(items, fact: method(:fact), type: ->(item) { source_type(item, company) })
  end

  # One fact as the Enrich page shows it: the finding it leads with, and the same fact as other pages state it.
  Fact = Data.define(:lead, :copies) do
    def items = [ lead, *copies ]
    def ids = items.map(&:candidate_id)
  end

  # The findings as facts, each once (Tosin, 27 Dec: Luna's listing came four times, once per page). Only findings
  # with the very same values are one fact: pages that disagree stay apart, so he sees both. It leads with a finding
  # Joy accepts (and Data Quality hasn't turned down), then the company's own page, the official record and the rest.
  # said_no: the findings Data Quality said no to, by id.
  def self.facts(items, company, said_no: {})
    facts = items.group_by { |item| same_fact(item) }.values.map do |same|
      lead, *copies = same.sort_by { |item| [ joy_accepts?(item) && !said_no.key?(item.candidate_id) ? 0 : 1, SourceType.rank(source_type(item, company)), item.candidate_id ] }
      Fact.new(lead:, copies:)
    end
    by_lead = facts.index_by { |fact| fact.lead.candidate_id }
    ordered(facts.map(&:lead), company).map { |lead| by_lead.fetch(lead.candidate_id) }
  end

  # How many facts wait for a company, each counted once however many pages state it.
  def self.count(company) = Candidate.where(id: ids(company)).map { |claim| same_fact(claim) }.uniq.size

  # What makes two findings the same fact: the same record and the same values (as Today groups them, OwnerInbox#groups).
  def self.same_fact(claim) = [ claim.kind, claim.subject_type, claim.subject_id, claim.payload.to_h.sort ]

  def self.joy_accepts?(item) = item.ai_recommendation == "recommend_publish" && item.status != "needs_review"

  # Its page may be published without a look of its own: Joy accepts it and Data Quality hasn't said no.
  def self.passes?(claim) = joy_accepts?(claim) && !DataQuality::Recommendations.says_no?(claim)

  def self.source_type(item, company) = SourceType.for(item.source.url, company.domain)

  # What a finding states, to tell whether two are about the same thing: the fields of a company claim,
  # a role, a technology; any other kind stands alone.
  def self.fact(item)
    payload = item.payload.to_h
    case item.kind
    when "organization" then [ item.kind, payload.except("name").keys.sort ]
    when "organization_role" then [ item.kind, payload["role"] ]
    when "organization_technology" then [ item.kind, payload["technology"] ]
    else [ item.kind, item.candidate_id ]
    end
  end
end
