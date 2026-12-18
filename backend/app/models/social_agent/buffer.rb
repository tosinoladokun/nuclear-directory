require "net/http"

# Publishes through Buffer (#769, PM 18 Nov): one API key (BUFFER_API_KEY, Render dashboard only) for both the
# LinkedIn Page and X, connected as channels in Buffer's free plan. Each post is scheduled DELAY ahead, so the
# kill switch can still cancel it; a later run reads back whether it went out and its link.
#
# Set up (Tosin): a Buffer account with only the X account and the LinkedIn Page connected; Settings › API › new key
# as BUFFER_API_KEY; each channel's id as BUFFER_X_CHANNEL_ID and BUFFER_LINKEDIN_CHANNEL_ID (Infra sets them).
class SocialAgent::Buffer
  ENDPOINT = URI("https://api.buffer.com")
  CHANNEL_KEYS = { "x" => "BUFFER_X_CHANNEL_ID", "linkedin" => "BUFFER_LINKEDIN_CHANNEL_ID" }.freeze
  # Time between handing a post to Buffer and its going out: the window in which the switch can stop it.
  DELAY = 15.minutes
  CREATE = <<~GQL.freeze
    mutation($input: CreatePostInput!) { createPost(input: $input) {
      ... on PostActionSuccess { post { id dueAt } } ... on MutationError { message } } }
  GQL

  class Error < StandardError; end
  # A refusal that is about the link card itself (Buffer's wording isn't documented): only then may an approved post fall back to its URL inline.
  CARD_REFUSAL = /attach|thumbnail|link|image|card|preview|url/i

  # Buffer Free allows 1,000 requests a channel per 30 days (2 channels: 2,000); we stop at 80% and say so (PM).
  MONTHLY_REQUESTS = ENV.fetch("BUFFER_MONTHLY_REQUESTS", "2000").to_i
  ALERT_AT = 0.8
  # Requests a post costs at most: create, a read or two, a cancel (Infra). Counted from the posts table, which keeps
  # them (the cache keeps a day).
  PER_POST = 4

  def self.requests_last_30_days(now: Time.current) = SocialPost.where.not(external_id: nil).since(now - 30.days).count * PER_POST
  def self.budget_spent? = requests_last_30_days >= MONTHLY_REQUESTS * ALERT_AT

  def self.configured? = ENV["BUFFER_API_KEY"].present? && CHANNEL_KEYS.values.all? { |key| ENV[key].present? }

  # An image post (#1062): Buffer takes its own copy of the picture from our public address (POST UPLOADS/url), and the post attaches it by the asset id.
  UPLOADS = URI("https://uploads.buffer.com/uploads/url")
  ASSETS = <<~GQL.freeze
    query($input: AssetsInput!) { assets(input: $input) { edges { node { id status } } } }
  GQL
  # Waits between reads of an asset Buffer is still preparing.
  ASSET_WAITS = [ 5, 10, 20 ].freeze

  def initialize(http: method(:deliver), now: -> { Time.current }, card: method(:page_card), upload: method(:post_upload), sleeper: ->(seconds) { sleep(seconds) })
    @http = http
    @now = now
    @card = card
    @upload = upload
    @sleeper = sleeper
  end

  # Schedules one post. Returns { id:, due_at: }.
  # LinkedIn only draws a preview card for a link attachment, not for a URL in the text (PM, 21 Nov: the first live post had none): the
  # attachment carries our page's own title, description and card image, and the text then has no raw URL. X builds its card from the
  # URL in the text (its metadata has no link attachment). When the page can't be read, the URL stays in the text, so the post still goes.
  # exact: the text is sent verbatim (our URL is already inside it); card / annotations: the graders' approved LinkedIn card and native mentions;
  # strict: no silent fallback of any kind (a changed body is a different post): a card that can't be read, or a request Buffer refuses, is an error
  # and nothing is posted. The last three are what a graders-approved post is sent with.
  # image: { url:, name: } (#1062): the post's picture, attached in place of any link card (Buffer allows one or the other): the link goes in the text
  # on both platforms. Taking Buffer's copy happens before anything is posted, so a failure there is a definite refusal, never an unknown outcome.
  def call(platform, text, link, exact: false, card: nil, annotations: nil, strict: false, image: nil)
    due = @now.call + DELAY
    asset_id = upload_image(image) if image
    card = nil if image
    card = card.to_h.deep_symbolize_keys.presence
    # The approved card is {title, description, image_url}; Buffer's link attachment is {url, title, description, thumbnail: {url}} with our tracked link.
    card = { url: link, title: card[:title], description: card[:description], thumbnail: { url: card[:image_url] } } if card && card[:image_url]
    card ||= @card.call(link) if platform == "linkedin" && !image
    raise Error, "its link card couldn't be read, so nothing was posted" if strict && platform == "linkedin" && card.nil? && !image

    annotations = Array(annotations).map { |annotation| annotation.to_h.deep_symbolize_keys }.presence if platform == "linkedin"
    body = exact || card ? text : "#{text}\n\n#{link}"
    input = { text: body, channelId: channel_id(platform), schedulingType: "automatic", mode: "customScheduled", dueAt: due.utc.iso8601 }
    metadata = { annotations:, linkAttachment: card }.compact
    input[:metadata] = { linkedin: metadata } if platform == "linkedin" && metadata.any?
    input[:assets] = [ { image: { id: asset_id } } ] if asset_id
    if strict
      begin
        return finish(create(input), due, asset_id)
      rescue Error => error
        # PM: a graders-approved post may go out with its URL inline ONLY after a definite refusal of the card attachment, with the native mentions kept and the
        # fallback reported (the sender's caller records it on the post). Any other refusal, and every uncertain reply, is never retried.
        raise unless platform == "linkedin" && card && error.message.match?(CARD_REFUSAL)

        retry_input = input.merge(text: "#{text}\n\n#{link}")
        retry_input[:metadata] = { linkedin: { annotations: }.compact } if annotations
        retry_input.delete(:metadata) unless annotations
        return finish(create(retry_input), due, asset_id).merge(fallback: "Buffer refused the card (#{error.message.truncate(120)}): posted with the URL inline#{' and the mentions kept' if annotations}")
      end
    end

    result =
      begin
        create(input)
      rescue Error
        # Buffer refused the request (a refusal means nothing was created, so a retry can't double-post; a timeout or odd reply is
        # Uncertain and never retried). When the attachment may be why, the post goes with the URL in its text instead (Infra, Backend).
        raise unless card

        create(input.except(:metadata).merge(text: "#{text}\n\n#{link}"))
      end
    finish(result, due, asset_id)
  end

  def finish(result, due, asset_id = nil)
    id = result.dig("post", "id") or raise SocialAgent::Uncertain, "Buffer didn't return the post's id"
    { id:, due_at: Time.zone.parse(result.dig("post", "dueAt").to_s) || due, image_asset_id: asset_id }.compact
  end

  # Takes a scheduled post back out of Buffer (the kill switch).
  def cancel(id) = graphql("mutation($input: DeletePostInput!) { deletePost(input: $input) { __typename } }", { input: { id: } })

  # Whether it went out: { status: "sent" | "error" | other, link: }.
  def status(id)
    post = graphql("query($input: PostInput!) { post(input: $input) { status externalLink } }", { input: { id: } }).fetch("post")
    { status: post["status"], link: post["externalLink"] }
  end

  private
    # Buffer's own copy of a picture, by its asset id. Any trouble is an Error: nothing has been posted yet.
    def upload_image(image)
      organization = ENV["BUFFER_ORGANIZATION_ID"].presence or raise Error, "BUFFER_ORGANIZATION_ID isn't set on Render"
      reply = @upload.call({ "url" => image.fetch(:url), "metadata" => { "name" => image.fetch(:name), "organizationId" => organization } })
      id = reply["id"] or raise Error, "Buffer didn't take the image"
      status = reply["status"]
      ASSET_WAITS.each do |seconds|
        break if status == "ready"
        raise Error, "Buffer couldn't prepare the image" if status == "failed"

        @sleeper.call(seconds)
        status = graphql(ASSETS, { input: { organizationId: organization, ids: [ id ] } }).dig("assets", "edges", 0, "node", "status")
      end
      raise Error, "Buffer didn't finish preparing the image (#{status || 'unknown'})" unless status == "ready"

      id
    rescue SocialAgent::Uncertain => error
      # Reading the asset is not creating the post: a timeout or odd reply here means nothing was posted, so it is a definite refusal, not an unknown outcome.
      raise Error, "couldn't read the image's state in Buffer (#{error.message.truncate(100)}), nothing posted"
    end

    def post_upload(body)
      raise Error, "Buffer isn't set up: BUFFER_API_KEY on Render" if ENV["BUFFER_API_KEY"].blank?

      request = Net::HTTP::Post.new(UPLOADS, "Content-Type" => "application/json", "Authorization" => "Bearer #{ENV.fetch('BUFFER_API_KEY')}", "Prefer" => "wait=30")
      request.body = body.to_json
      response = Net::HTTP.start(UPLOADS.host, UPLOADS.port, use_ssl: true, open_timeout: 10, read_timeout: 45) { |http| http.request(request) }
      raise Error, "Buffer couldn't take the image (#{response.code}): #{response.body.to_s.truncate(200)}" unless %w[200 202].include?(response.code)

      JSON.parse(response.body)
    rescue JSON::ParserError, Net::OpenTimeout, Net::ReadTimeout, EOFError, Errno::ECONNRESET, OpenSSL::SSL::SSLError => error
      raise Error, "Buffer couldn't take the image (#{error.class}), nothing posted"
    end

    def create(input)
      result = graphql(CREATE, { input: })["createPost"] or raise SocialAgent::Uncertain, "Buffer's reply had no createPost"
      raise Error, "Buffer said: #{result['message']}" if result["message"]

      result
    end

    # Our page's own link preview, read from its og tags: { url:, title:, description:, thumbnail: { url: } }, or nil.
    def page_card(link)
      uri = URI(link)
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: 5, read_timeout: 10) { |http| http.get(uri.request_uri, "User-Agent" => DataQuality::Fetcher::USER_AGENT) }
      return unless response.is_a?(Net::HTTPSuccess)

      doc = Nokogiri::HTML(response.body.to_s)
      og = ->(name) { doc.at_css(%(meta[property="og:#{name}"]))&.[]("content").to_s.squish.presence }
      title, image = og.("title"), og.("image")
      return unless title && image

      { url: link, title:, description: og.("description"), thumbnail: { url: image } }.compact
    rescue StandardError
      nil
    end

    # The brand channels by their Buffer ids (Infra): never found by service, so a personal profile or a second
    # account on the same Buffer login can't get the post.
    def channel_id(platform) = ENV[CHANNEL_KEYS.fetch(platform)].presence || raise(Error, "#{CHANNEL_KEYS.fetch(platform)} isn't set on Render")

    def graphql(query, variables = {})
      raise Error, "Buffer isn't set up: BUFFER_API_KEY on Render" if ENV["BUFFER_API_KEY"].blank?

      request = Net::HTTP::Post.new(ENDPOINT, "Content-Type" => "application/json", "Authorization" => "Bearer #{ENV.fetch('BUFFER_API_KEY')}")
      request.body = { query:, variables: }.to_json
      body = @http.call(request)
      raise Error, "Buffer said: #{Array(body['errors']).map { |error| error['message'] }.to_sentence}" if body["errors"].present?

      body["data"] or raise SocialAgent::Uncertain, "Buffer's reply had no data"
    end

    def deliver(request)
      response = Net::HTTP.start(ENDPOINT.host, ENDPOINT.port, use_ssl: true, open_timeout: 10, read_timeout: 30) { |http| http.request(request) }
      code = response.code.to_i
      raise Error, "Buffer said #{code}: #{response.body.to_s.truncate(200)}" if code.between?(400, 499) && code != 429
      raise SocialAgent::Uncertain, "Buffer said #{code}" unless response.is_a?(Net::HTTPSuccess)

      JSON.parse(response.body)
    rescue JSON::ParserError
      raise SocialAgent::Uncertain, "Buffer's reply wasn't readable"
    rescue Net::OpenTimeout => error
      raise Error, "couldn't reach Buffer (#{error.class}), nothing sent"
    rescue Net::ReadTimeout, EOFError, Errno::ECONNRESET, OpenSSL::SSL::SSLError => error
      raise SocialAgent::Uncertain, error.class.name
    end
end
