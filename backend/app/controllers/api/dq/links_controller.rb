# Everyone in a category, with a tag, or with a kind of link, for Data Quality. Read only.
#
#   GET /api/dq/links?type=category&key=project_developer[&status=verified,pending][&after=<id>]
#   GET /api/dq/links?type=tag&key=microreactor
#   GET /api/dq/links?type=company_link&key=co_owns          (company= gives one company's, either end)
#   GET /api/dq/links?type=plant_link&key=owns&plant=12
#   => { links: [{ id, key, status, company: {…}, quotes: […] }], next_after: id or null }
# key is exact: a parent category or tag doesn't include its children.
class Api::Dq::LinksController < ActionController::API
  include Api::DqReads

  def index
    only_filters!(:type, :key, :company, :plant, :status, :after)
    type = type_sent or raise BadFilter, "send one type: #{DqRecords::LINKS.keys.join(', ')}"
    raise BadFilter, "plant goes with plant_link" if params.key?(:plant) && type != "plant_link"

    scope = DqRecords.links(type, company: id(:company), plant: id(:plant))
    keys = choices(:key, DqRecords.keys(type))
    scope = DqRecords.with_keys(type, scope, keys) if keys
    statuses = choices(:status, Verifiable::VERIFICATION_STATUSES)
    scope = scope.where(verification_status: statuses) if statuses
    links, next_after = page(scope)
    render json: { links: DqRecords.link_rows(type, links), next_after: }
  end

  private
    def type_sent = choices(:type, DqRecords::LINKS.keys)&.then { |types| types.first if types.one? }
end
