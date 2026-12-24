# Data Quality proposes a company's website (#758): a website claim for the owner to decide in Today, like the one
# Enrich makes when a thin site names another. Nothing is changed here. The page that shows the website must already
# be stored (Enrich reads it), and the quote must be on it.
#
#   POST /api/dq/website_claims   { "id": 291, "website": "https://www.moltexenergy.com",
#                                   "source_url": "https://moltexenergyltd.com/", "quote": "href=\"https://www.moltexenergy.com/\"" }
#                                 => { "ok": true, "claim_id": 123 } or { "ok": false, "error": "…" }
class Api::Dq::WebsiteClaimsController < ActionController::API
  include Api::DqAgent

  PER_DAY = 10
  NOTE = "Proposed by Data Quality (a website for an existing company)".freeze

  def create
    company = Organization.where(verification_status: %w[verified pending]).find_by(id: params[:id].to_s.match?(/\A[1-9]\d*\z/) ? params[:id].to_i : nil)
    return refuse("no live or pending company has this number") unless company

    host = (URI.parse(params[:website].to_s.strip).host.to_s.downcase if params[:website].to_s.strip.match?(%r{\Ahttps://[^\s/]+/?\z}))
    return refuse("send the website as its https home page, like https://example.com") if host.blank? || !host.include?(".")
    return refuse("that is already its website") if same_site?(company.website, host)

    source = Source.find_by(url: params[:source_url].to_s.strip, source_kind: Admin::RecordEnrichController::SOURCE_KIND)
    return refuse("source_url must be a page Enrich has stored; ask Enrich to read the company first") unless source&.crawl_ok? && source.content_text.present?

    quote = params[:quote].to_s.squish
    return refuse("the quote must name the website and be on the stored page") unless quote.downcase.include?(host.delete_prefix("www.")) && source.content_text.squish.include?(quote)
    return refuse("today's #{PER_DAY} website proposals are made") if Candidate.where(notes: NOTE, created_at: Time.current.all_day).count >= PER_DAY

    payload = { "name" => company.name, "website" => "https://#{host}" }
    if Candidate.where(kind: "organization", status: %w[new matched needs_review]).where("candidates.payload @> ?", payload.to_json).exists?
      return refuse("that website is already proposed")
    end

    claim = Candidate.create!(source:, kind: "organization", status: "new", payload:, quote:, notes: NOTE)
    DataQuality::RunJob.perform_later(Admin::RecordEnrichController::SOURCE_KIND)
    render json: { ok: true, claim_id: claim.id }
  end

  private
    def refuse(error) = render(json: { ok: false, error: }, status: :unprocessable_content)

    def same_site?(website, host)
      current = (URI.parse(website.to_s.strip).host.to_s.downcase.delete_prefix("www.") rescue "")
      current.present? && current == host.delete_prefix("www.")
    end
end
