require "test_helper"

# #1062: an approved draft can carry one picture (a 4:5 PNG) in place of a link card. It is kept by its hash, served at a stable public
# address, and part of the content hash Data Quality approves, so a changed picture needs a new approval.
class Api::SocialImagePostsTest < ActionDispatch::IntegrationTest
  TOKEN = "approve-token"
  BY = "human:tosin"
  PAGE = Struct.new(:x) do
    def get(url, **) = DataQuality::Fetcher::Response.new(url: "", kind: :ok, status: 200, body: "<p>Vistra generates electricity in Irving.</p>", etag: nil, last_modified: nil, reason: "x", block_reference: nil,
      content_type: "text/html", truncated: false)
  end
  TEXT = "Meet Vistra Corporation.\n\nBased in Irving, TX, Vistra generates and sells electricity and operates nuclear plants. Its releases record signed 20-year nuclear power agreements with AWS and Meta.".freeze

  def png(width = 1080, height = 1350) = Vips::Image.black(width, height).write_to_buffer(".png")

  setup do
    ENV["SOCIAL_APPROVE_TOKEN_DIGEST"] = Digest::SHA256.hexdigest(TOKEN)
    SocialAgent::ApprovedDraft.fetcher = PAGE.new
    SocialAgent.draft_fetcher = PAGE.new
    Api::SocialApproval::RATE_LIMIT_STORE.clear
    @company = Organization.create!(name: "Vistra Corporation", slug: "vistra-corporation", website: "https://vistracorp.com", domain: "vistracorp.com", verification_status: "verified", verified_by: BY,
      verified_at: 1.year.ago, description: "Power generation and retail electricity company.", hq_city: "Irving", hq_state: "TX")
    Evidence.create!(subject: @company, source: Source.create!(url: "https://vistracorp.com/about", source_kind: "web_page", crawl_status: "ok"), quote: "Power generation and retail electricity company. Irving, TX", found_by: "human")
    @image = png
    @sha = SocialPostImage.sha256(@image)
  end

  teardown do
    ENV.delete("SOCIAL_APPROVE_TOKEN_DIGEST")
    ENV.delete("SOCIAL_POSTING_ENABLED")
    SocialAgent::ApprovedDraft.fetcher = nil
    SocialAgent.draft_fetcher = nil
    SocialAgent.senders.delete("x")
    SocialAgent.senders.delete("linkedin")
  end

  def link(platform) = "https://nuclear-directory.org/companies/vistra-corporation?utm_source=#{platform}&utm_medium=social&utm_campaign=vistra-corporation"

  # dq: false = Data Quality has not recorded its PASS for the hashes.
  def approve(platform: "x", image: @image, dq: true, **overrides)
    Api::SocialApproval::RATE_LIMIT_STORE.clear
    link = link(platform)
    params = { platform:, slug: "vistra-corporation", text: TEXT, link:, sha256: Digest::SHA256.hexdigest("#{TEXT}\n\n#{link}"), graders: %w[GTM Founder DQ] }
    params[:image_base64] = Base64.strict_encode64(image) if image
    params[:content_payload_sha256] = SocialAgent::ApprovedDraft.image_content_hash(text: TEXT, link:, annotations: [], image_sha256: SocialPostImage.sha256(image)) if image
    params.merge!(overrides)
    if dq
      [ params[:sha256], params[:content_payload_sha256] ].compact.each { |sha| SocialApproval.find_or_create_by!(platform:, slug: "vistra-corporation", sha256: sha, approved_by: "agent:data-quality") }
    end
    post api_social_approved_drafts_path, params:, headers: { "Authorization" => "Bearer #{TOKEN}" }, as: :json
  end

  test "an image draft on X or LinkedIn keeps the picture by its hash and answers with its public address" do
    %w[x linkedin].each do |platform|
      approve(platform:)
      assert_response :created, response.body
      body = response.parsed_body
      assert_equal [ @sha, "https://nuclear-directory.org/social-images/#{@sha}.png" ], [ body["image_sha256"], body["image_url"] ]
      post = SocialPost.find(body["id"])
      assert_equal [ @sha, nil ], [ post.image_sha256, post.card ]
      SocialPost.delete_all
    end
    assert_equal 1, SocialPostImage.where(sha256: @sha).count, "the same picture is one row"
  end

  test "the picture is served at its address, to anyone, and never changes" do
    approve
    get "/social-images/#{@sha}.png"
    assert_response :success
    assert_equal "image/png", response.media_type
    assert_equal @image.b, response.body.b
    assert_match(/immutable/, response.headers["Cache-Control"])
    get "/social-images/#{'0' * 64}.png"
    assert_response :not_found
  end

  test "refused: not a PNG, not 4:5, too small, bad base64, a link card beside it, no content hash, none from Data Quality" do
    approve(image: "GIF89a not a png".b)
    assert_match(/isn't a PNG/, response.parsed_body["errors"].join)
    approve(image: png(1080, 1080))
    assert_match(/must be 4:5/, response.parsed_body["errors"].join)
    approve(image: png(400, 500))
    assert_match(/must be 4:5/, response.parsed_body["errors"].join)
    approve(image_base64: "!!not base64!!")
    assert_match(/isn't valid base64/, response.parsed_body["errors"].join)
    approve(card: { title: "t", description: "d", image_url: "https://nuclear-directory.org/cards/x.png" })
    assert_match(/no link card/, response.parsed_body["errors"].join)
    approve(content_payload_sha256: "0" * 64)
    assert_match(/doesn't match the canonical JSON/, response.parsed_body["errors"].join)
    SocialApproval.delete_all
    approve(dq: false)
    assert_match(/not recorded a PASS/, response.parsed_body["errors"].join)
    assert_equal 0, SocialPost.count
    assert_equal 0, SocialPostImage.count
  end

  test "a different picture is a different hash and needs its own approval" do
    approve
    assert_response :created
    SocialPost.delete_all
    other = Vips::Image.black(1080, 1350).linear([ 1 ], [ 40 ]).write_to_buffer(".png")
    refute_equal @sha, SocialPostImage.sha256(other)
    approve(image: other, content_payload_sha256: SocialAgent::ApprovedDraft.image_content_hash(text: TEXT, link: link("x"), annotations: [], image_sha256: @sha))
    assert_response :unprocessable_entity
    assert_match(/doesn't match the canonical JSON/, response.parsed_body["errors"].join)
  end

  test "sent with its picture's address, no card, and refused when the picture or its approval no longer stands" do
    monday = Time.find_zone(SocialAgent::ZONE).local(2026, 11, 23, 10, 0)
    ENV["SOCIAL_POSTING_ENABLED"] = "on"
    SocialChannel.for("linkedin").update!(mode: "drafts")
    sent = []
    SocialAgent.senders["linkedin"] = ->(text, link, **payload) { sent << [ text, link, payload ]; { id: "9", permalink: "https://linkedin.com/p/9" } }
    travel_to(monday) do
      approve(platform: "linkedin")
      post = SocialPost.last
      assert_nil SocialAgent.send_draft(post, now: monday).last
      text, link, payload = sent.last
      assert_equal [ TEXT, link("linkedin") ], [ text, link ]
      assert_equal({ url: "https://nuclear-directory.org/social-images/#{@sha}.png", name: "#{@sha}.png" }, payload[:image])
      assert_nil payload[:card]
    end
  end

  test "an image post is not sent when its stored picture or the approval of its hash is gone" do
    monday = Time.find_zone(SocialAgent::ZONE).local(2026, 11, 23, 10, 0)
    ENV["SOCIAL_POSTING_ENABLED"] = "on"
    SocialChannel.for("x").update!(mode: "drafts")
    SocialAgent.senders["x"] = ->(*) { flunk "never sent" }
    travel_to(monday) do
      approve
      post = SocialPost.last
      SocialApproval.where(sha256: post.content_payload_sha256).delete_all
      assert_match(/approval of its content hash is no longer on file/, SocialAgent.send_draft(post.reload, now: monday).last)
      SocialApproval.create!(platform: "x", slug: "vistra-corporation", sha256: post.content_payload_sha256, approved_by: "agent:data-quality")
      post.update_columns(text: "#{TEXT} Changed.")
      assert_match(/no longer matches/, SocialAgent.send_draft(post.reload, now: monday).last)
      post.update_columns(text: TEXT)
      SocialPostImage.delete_all
      assert_match(/its image is missing/, SocialAgent.send_draft(post.reload, now: monday).last)
    end
  end

  test "a link may carry a lowercase utm_content format, kept on the post; anything else after the campaign is refused" do
    approve(image: nil, link: "#{link('x')}&utm_content=stat-card")
    assert_response :unprocessable_entity, "the text hash was made from the plain link"
    link = "#{link('x')}&utm_content=stat-card"
    approve(image: nil, link:, sha256: Digest::SHA256.hexdigest("#{TEXT}\n\n#{link}"))
    assert_response :created, response.body
    assert_equal "stat-card", SocialPost.last.utm_format
    SocialPost.delete_all
    %w[Stat-Card stat_card stat1].each do |bad|
      bad_link = "#{link('x')}&utm_content=#{bad}"
      approve(image: nil, link: bad_link, sha256: Digest::SHA256.hexdigest("#{TEXT}\n\n#{bad_link}"))
      assert_response :unprocessable_entity, bad
      assert_match(/the link must be/, response.parsed_body["errors"].join)
    end
  end

  test "the picture's bytes are cleared once nothing can send it, and its address then stops serving" do
    now = Time.current
    approve
    post = SocialPost.last
    SocialPostImage.update_all(created_at: 2.hours.ago)
    SocialPostImage.sweep(now:)
    assert SocialPostImage.find_by(sha256: @sha).data, "a draft whose day is ahead keeps it"
    post.update_columns(status: "queued")
    SocialPostImage.sweep(now:)
    assert SocialPostImage.find_by(sha256: @sha).data, "queued keeps it"
    post.update_columns(status: "posted")
    SocialPostImage.sweep(now:)
    image = SocialPostImage.find_by(sha256: @sha)
    assert_nil image.data
    assert image.cleared_at
    assert_equal [ @image.bytesize, @sha ], [ image.byte_size, image.sha256 ]
    get "/social-images/#{@sha}.png"
    assert_response :not_found
  end

  test "an unsent draft keeps its picture 14 days, then loses it; a recent upload is kept the first hour" do
    now = Time.current
    approve
    post = SocialPost.last
    post.update_columns(created_at: 15.days.ago, send_on: 10.days.ago.to_date)
    SocialPostImage.update_all(created_at: 15.days.ago)
    SocialPostImage.sweep(now:)
    assert_nil SocialPostImage.find_by(sha256: @sha).data
    SocialPostImage.update_all(data: @image, cleared_at: nil, created_at: 10.minutes.ago)
    post.update_columns(status: "cancelled")
    SocialPostImage.sweep(now:)
    assert SocialPostImage.find_by(sha256: @sha).data
  end

  test "an image is never cleared while another post still needs the same picture" do
    approve
    first = SocialPost.last
    first.update_columns(status: "posted")
    link = link("linkedin")
    approve(platform: "linkedin")
    SocialPostImage.update_all(created_at: 2.hours.ago)
    SocialPostImage.sweep
    assert SocialPostImage.find_by(sha256: @sha).data
  end

  test "the image upload is a filtered parameter" do
    assert_equal({ "image_base64" => "[FILTERED]" }, ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters).filter({ "image_base64" => "iVBOR" }))
  end

  test "a truncated or header-only PNG is an image refusal, never an error" do
    approve(image: @image[0, 40], content_payload_sha256: "0" * 64)
    assert_response :unprocessable_entity
    assert_match(/can't be read/, response.parsed_body["errors"].join)
    approve(image: @image[0, 20], content_payload_sha256: "0" * 64)
    assert_response :unprocessable_entity
    assert_match(/isn't a PNG/, response.parsed_body["errors"].join)
    assert_equal 0, SocialPostImage.count
  end

  test "the same picture saved twice is one row, and a cleared one gets its bytes back" do
    2.times { SocialPostImage.store!(@image) }
    assert_equal 1, SocialPostImage.count
    SocialPostImage.update_all(data: nil, cleared_at: Time.current)
    SocialPostImage.store!(@image)
    row = SocialPostImage.first
    assert_equal [ @image.b, nil ], [ row.data, row.cleared_at ]
  end

  test "an X image draft that lost its image reference is not sent as plain text" do
    monday = Time.find_zone(SocialAgent::ZONE).local(2026, 11, 23, 10, 0)
    ENV["SOCIAL_POSTING_ENABLED"] = "on"
    SocialChannel.for("x").update!(mode: "drafts")
    SocialAgent.senders["x"] = ->(*) { flunk "never sent" }
    travel_to(monday) do
      approve
      post = SocialPost.last
      post.update_columns(image_sha256: nil)
      assert_match(/approved with an image/, SocialAgent.send_draft(post.reload, now: monday).last)
    end
  end

  test "a draft whose picture's bytes were cleared is refused, not an error, and resubmitting the picture serves it again" do
    monday = Time.find_zone(SocialAgent::ZONE).local(2026, 11, 23, 10, 0)
    ENV["SOCIAL_POSTING_ENABLED"] = "on"
    SocialChannel.for("x").update!(mode: "drafts")
    SocialAgent.senders["x"] = ->(*) { flunk "never sent" }
    travel_to(monday) do
      approve
      post = SocialPost.last
      SocialPostImage.update_all(data: nil, cleared_at: Time.current)
      assert_match(/its image is missing/, SocialAgent.send_draft(post.reload, now: monday).last)
      get "/social-images/#{@sha}.png"
      assert_response :not_found
      SocialPostImage.store!(@image)
      get "/social-images/#{@sha}.png"
      assert_response :success
    end
  end
end
