# Data Quality asks Enrich to read some companies' own pages (#1082): what the admin's Read its pages button does,
# so the findings reach Today the same way. At most MAX_IDS companies a call; a company that can't be read says why.
#
#   POST /api/dq/enrich   { "ids": [14, 32, 37] }
#                         => { "results": [{ "id": 14, "name": "…", "ok": true, "status": "queued" },
#                                          { "id": 5, "ok": false, "error": "It has no website or SEC number to read yet. …" }] }
class Api::Dq::EnrichController < ActionController::API
  include Api::DqAgent

  MAX_IDS = 5

  def create
    # A list of whole numbers only: a lone number, "014" (octal to Ruby) or "1.5" is refused, never read as another company.
    raw = params[:ids]
    ids = raw.map { |id| id.is_a?(Integer) || id.to_s.match?(/\A[1-9]\d*\z/) ? id.to_i : nil } if raw.is_a?(Array)
    return render(json: { error: "send ids as a list of company numbers" }, status: :unprocessable_content) if ids.blank? || ids.any?(&:nil?)

    ids = ids.uniq
    return render(json: { error: "send at most #{MAX_IDS} companies at once" }, status: :unprocessable_content) if ids.size > MAX_IDS

    results = ids.map { |id| ask(id) }
    # One job reads everything asked for.
    DataQuality::RunJob.perform_later(Admin::RecordEnrichController::SOURCE_KIND) if results.any? { |result| result[:ok] }
    render json: { results: }
  end

  private
    def ask(id)
      company = Organization.where(verification_status: %w[verified pending]).find_by(id:)
      return { id:, ok: false, error: "no live or pending company has this number" } unless company

      refusal = Admin::RecordEnrichController.request!(company, queue: false, by: "dq")
      refusal ? { id:, name: company.name, ok: false, error: refusal } : { id:, name: company.name, ok: true, status: Admin::RecordEnrichController.status(company.reload) }
    end
end
