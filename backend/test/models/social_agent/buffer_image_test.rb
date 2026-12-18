require "test_helper"

# #1062: a post with a picture. Buffer takes its own copy from our public address, and the post attaches it by id, with no link card.
class SocialAgent::BufferImageTest < ActiveSupport::TestCase
  KEYS = { "BUFFER_API_KEY" => "dummy", "BUFFER_X_CHANNEL_ID" => "ch-x", "BUFFER_LINKEDIN_CHANNEL_ID" => "ch-li", "BUFFER_ORGANIZATION_ID" => "org-1" }.freeze
  IMAGE = { url: "https://nuclear-directory.org/social-images/#{'a' * 64}.png", name: "#{'a' * 64}.png" }.freeze
  LINK = "https://nuclear-directory.org/companies/acme?utm_source=x".freeze

  setup do
    @saved = ENV.to_h.slice(*KEYS.keys)
    ENV.update(KEYS)
    @requests = []
    @replies = [ { "data" => { "createPost" => { "post" => { "id" => "p1", "dueAt" => "2026-11-16T16:45:00Z" } } } } ]
    @uploads = []
    @upload_reply = { "id" => "asset-1", "status" => "ready" }
    @waits = []
    now = Time.utc(2026, 11, 16, 16, 30)
    @buffer = SocialAgent::Buffer.new(http: ->(request) { @requests << JSON.parse(request.body); @replies.shift }, now: -> { now },
      card: ->(_) { flunk "an image post reads no card" }, upload: ->(body) { @uploads << body; @upload_reply }, sleeper: ->(seconds) { @waits << seconds })
  end

  teardown { KEYS.each_key { |key| @saved.key?(key) ? ENV[key] = @saved[key] : ENV.delete(key) } }

  test "Buffer takes the picture from our address, and the post attaches its id with no link attachment, on both platforms" do
    %w[x linkedin].each do |platform|
      @replies << { "data" => { "createPost" => { "post" => { "id" => "p1", "dueAt" => "2026-11-16T16:45:00Z" } } } } if @replies.empty?
      @buffer.call(platform, "Meet Acme.", LINK, strict: true, image: IMAGE)
      input = @requests.last["variables"]["input"]
      assert_equal [ { "image" => { "id" => "asset-1" } } ], input["assets"]
      assert_equal "Meet Acme.\n\n#{LINK}", input["text"], "the link is in the text: an image post has no card"
      assert_nil input.dig("metadata", "linkedin", "linkAttachment")
    end
    assert_equal "asset-1", @buffer.call("x", "Meet Acme.", LINK, strict: true, image: IMAGE.merge(name: "b.png")).then { |sent| sent[:image_asset_id] } if @replies.push({ "data" => { "createPost" => { "post" => { "id" => "p9", "dueAt" => "2026-11-16T16:45:00Z" } } } })
    assert_equal({ "url" => IMAGE[:url], "metadata" => { "name" => IMAGE[:name], "organizationId" => "org-1" } }, @uploads.first)
  end

  test "an exact X text is sent as it is, and LinkedIn mentions stay" do
    annotation = { id: "1", entity: "urn:li:organization:1", start: 5, length: 4, link: "https://www.linkedin.com/company/acme", localizedName: "Acme", vanityName: "acme" }
    @buffer.call("x", "Meet Acme #{LINK}", LINK, exact: true, strict: true, image: IMAGE)
    assert_equal "Meet Acme #{LINK}", @requests.last["variables"]["input"]["text"]
    @replies << { "data" => { "createPost" => { "post" => { "id" => "p2", "dueAt" => "2026-11-16T16:45:00Z" } } } }
    @buffer.call("linkedin", "Meet Acme.", LINK, annotations: [ annotation ], strict: true, image: IMAGE)
    assert_equal [ annotation.stringify_keys ], @requests.last["variables"]["input"].dig("metadata", "linkedin", "annotations")
  end

  test "an asset still being prepared is read again after a wait, then attached" do
    @upload_reply = { "id" => "asset-1", "status" => "processing" }
    @replies.unshift({ "data" => { "assets" => { "edges" => [ { "node" => { "id" => "asset-1", "status" => "ready" } } ] } } })
    @buffer.call("x", "Meet Acme.", LINK, strict: true, image: IMAGE)
    assert_equal [ 5 ], @waits
    assert_equal "asset-1", @requests.last["variables"]["input"]["assets"].first.dig("image", "id")
  end

  test "an asset that fails or never finishes is a definite refusal and nothing is posted" do
    @upload_reply = { "id" => "asset-1", "status" => "failed" }
    assert_raises(SocialAgent::Buffer::Error) { @buffer.call("x", "Meet Acme.", LINK, strict: true, image: IMAGE) }
    @upload_reply = { "id" => "asset-1", "status" => "processing" }
    @replies.replace(Array.new(3) { { "data" => { "assets" => { "edges" => [ { "node" => { "status" => "processing" } } ] } } } })
    assert_raises(SocialAgent::Buffer::Error) { @buffer.call("x", "Meet Acme.", LINK, strict: true, image: IMAGE) }
    assert_empty @requests.select { |request| request["query"].to_s.include?("createPost") }
  end

  test "no organization id set means nothing is uploaded or posted" do
    ENV.delete("BUFFER_ORGANIZATION_ID")
    error = assert_raises(SocialAgent::Buffer::Error) { @buffer.call("x", "Meet Acme.", LINK, strict: true, image: IMAGE) }
    assert_match "BUFFER_ORGANIZATION_ID", error.message
    assert_empty @uploads
  end

  test "a post that Buffer might have created is still unknown, never retried, with the picture too" do
    @replies.clear
    http = SocialAgent::Buffer.new(http: ->(_) { raise SocialAgent::Uncertain, "timeout" }, now: -> { Time.utc(2026, 11, 16, 16, 30) }, card: ->(_) { nil }, upload: ->(_) { @upload_reply })
    assert_raises(SocialAgent::Uncertain) { http.call("x", "Meet Acme.", LINK, strict: true, image: IMAGE) }
  end

  test "a failed read of the asset's state is a definite refusal, not an unknown post" do
    @upload_reply = { "id" => "asset-1", "status" => "processing" }
    @buffer = SocialAgent::Buffer.new(http: ->(_) { raise SocialAgent::Uncertain, "timeout" }, now: -> { Time.utc(2026, 11, 16, 16, 30) },
      card: ->(_) { nil }, upload: ->(_) { @upload_reply }, sleeper: ->(_) { })
    assert_raises(SocialAgent::Buffer::Error) { @buffer.call("x", "Meet Acme.", LINK, strict: true, image: IMAGE) }
  end
end
