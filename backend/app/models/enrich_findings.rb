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
    (scope.ids + found_site.ids).uniq.sort
  end

  # The findings in the order the Enrich page lists them (#1030): findings that state the same fact sit together,
  # the company's own page and the official record before news and third-party pages.
  def self.ordered(items, company)
    SourceType.order(items, fact: method(:fact), type: ->(item) { source_type(item, company) })
  end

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
