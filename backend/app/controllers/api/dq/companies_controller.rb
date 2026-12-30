# A company as it is stored, whatever its status, for Data Quality. Read only.
#
#   GET /api/dq/companies?name=exodys     companies whose name or other name has these words: { companies: [{ id, slug, name, status }], next_after }
#   GET /api/dq/companies/337             (or its slug) every field, with its categories, tags, company links and plant
#                                         links, each with its id, status, who decided it and its quotes
# A company has at most DqRecords::LIST of each; totals counts them all, and /api/dq/links?company= pages through the rest.
class Api::Dq::CompaniesController < ActionController::API
  include Api::DqReads

  def index
    only_filters!(:name, :after)
    name = text(:name) or raise BadFilter, "send name"
    companies, next_after = page(DqRecords.named(Organization, OrganizationAlias, :organization_id, name))
    render json: { companies: companies.map { |company| DqRecords.brief(company) }, next_after: }
  end

  def show
    only_filters!
    company = DqRecords.find(Organization, params[:id]) or return render(json: { error: "no company #{params[:id]}" }, status: :not_found)
    render json: { company: DqRecords.company(company) }
  end
end
