# A plant, site or unit as it is stored, whatever its status, for Data Quality. Read only.
#
#   GET /api/dq/plants?name=vogtle     plants whose name or other name has these words: { plants: [{ id, slug, name, status }], next_after }
#   GET /api/dq/plants/12              (or its slug) every field, its units, and its owners, operators and other companies,
#                                      each with its share, status and quotes
class Api::Dq::PlantsController < ActionController::API
  include Api::DqReads

  def index
    only_filters!(:name, :after)
    name = text(:name) or raise BadFilter, "send name"
    plants, next_after = page(DqRecords.named(Facility, FacilityAlias, :facility_id, name))
    render json: { plants: plants.map { |plant| DqRecords.brief(plant) }, next_after: }
  end

  def show
    only_filters!
    plant = DqRecords.find(Facility, params[:id]) or return render(json: { error: "no plant #{params[:id]}" }, status: :not_found)
    render json: { plant: DqRecords.plant(plant) }
  end
end
