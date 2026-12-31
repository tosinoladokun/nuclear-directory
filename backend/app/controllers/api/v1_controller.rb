# The public API, /api/v1 (documented at /api): companies, plants and categories as JSON, from the newest dataset release
# (ReleaseData::PublicApi). Read only, no key, session or cookie, open to any origin. It never touches the database.
class Api::V1Controller < ActionController::API
  RATE_LIMIT = 60
  RATE_LIMIT_STORE = ActiveSupport::Cache::MemoryStore.new(size: 2.megabytes)

  # First, so that a refusal can be read by a page on another site too.
  before_action { response.headers["Access-Control-Allow-Origin"] = "*" }
  # Kept by a hash of the IP, in this process's memory, like the snapshot's and the MCP server's.
  rate_limit to: RATE_LIMIT, within: 1.minute, store: RATE_LIMIT_STORE,
    by: -> { Digest::SHA256.hexdigest("#{request.remote_ip}:#{Rails.application.secret_key_base}") },
    with: -> { refuse(:too_many_requests, "More than #{RATE_LIMIT} requests in a minute. Try again in a minute.", retry_after: 60) }

  rescue_from(ReleaseData::PublicApi::BadRequest) { |error| refuse(:bad_request, error.message) }
  rescue_from(ReleaseData::PublicApi::NotFound) { |error| refuse(:not_found, error.message) }
  rescue_from(ReleaseData::Unavailable) { |error| refuse(:service_unavailable, error.message, retry_after: 60) }

  def companies = answer(:companies)
  def company = answer(:company, params[:slug])
  def plants = answer(:plants)
  def plant = answer(:plant, params[:slug])
  def categories = answer(:categories)
  def unknown = refuse(:not_found, "No such address. See #{api_docs_url}.")

  private
    # A query string Rails can't read (q=%FF, or q=a&q[b]=c) fails before any callback or rescue_from runs.
    def process_action(*)
      super
    rescue ActionController::BadRequest
      response.headers["Access-Control-Allow-Origin"] = "*"
      refuse(:bad_request, "The query string can't be read. Send each parameter once, as UTF-8 text.")
    end

    def answer(question, *slug)
      result = ReleaseData::PublicApi.new(request.query_parameters).public_send(question, *slug)
      track(question, result[:total] || (question == :categories ? result[:categories].size : 1))
      # A release is replaced once a month.
      expires_in 1.hour, public: true
      render json: result
    end

    def refuse(status, message, retry_after: nil)
      response.headers["Retry-After"] = retry_after.to_s if retry_after
      render json: { error: message }, status:
    end

    # Anonymous, as every event: which address, how much it found, the program's name and the words searched
    # (never ones that hold an email address or a phone number).
    def track(address, results)
      query = Analytics.recorded_words(request.query_parameters["q"])
      Analytics.capture("api_called", { address: address.to_s, results:, client: request.user_agent.to_s[/\A[^\/\s]+/]&.first(60), query: }.compact)
    end
end
