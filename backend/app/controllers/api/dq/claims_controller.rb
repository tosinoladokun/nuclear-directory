# Claims with their status, the automatic checker's answer and Data Quality's own, for Data Quality. Read only.
#
#   GET /api/dq/claims?ids=13397,13398
#   GET /api/dq/claims?company=441                       about it, its categories, tags, links, deal terms and licensing
#   GET /api/dq/claims?subject_type=OrganizationRole&subject_id=678
#   GET /api/dq/claims?status=new,matched&kind=organization_role&since=2026-12-29[&after=<id>]
#   => { claims: [{ id, kind, status, payload, quote, source, checker, … }], next_after: id or null }
# Filters add up; at least one is needed. since is when the claim was made.
class Api::Dq::ClaimsController < ActionController::API
  include Api::DqReads
  FILTERS = %i[ids company subject_type subject_id status kind since].freeze

  def index
    only_filters!(*FILTERS, :after)
    raise BadFilter, "send at least one of #{FILTERS.join(', ')}" if FILTERS.none? { |name| params.key?(name) }

    claims, next_after = page(filtered)
    render json: { claims: DqRecords.claims(claims), next_after: }
  end

  private
    def filtered
      company, type, subject_id = id(:company), choices(:subject_type, DqRecords::SUBJECTS), id(:subject_id)
      raise BadFilter, "send subject_type with subject_id" if subject_id && type.nil?

      { id: ids(:ids), subject_type: type, subject_id:, status: choices(:status, Candidate.statuses.keys),
        kind: choices(:kind, Candidate::KINDS), created_at: time(:since)&.then { |at| at.. } }
        .compact.reduce(company ? ClosedCompany.claims([ company ]) : Candidate.all) { |scope, (column, value)| scope.where(column => value) }
    end
end
