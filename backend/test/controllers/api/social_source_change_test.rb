require "test_helper"

# GTM gives a waiting approved post another source page, with Data Quality's yes and once the server has opened it.
class Api::SocialSourceChangeTest < ActionDispatch::IntegrationTest
  TOKEN = "approve-token"
  OLD = "https://example.com/old"
  NEW = "https://example.org/new-page"
  NOW = Time.find_zone(SocialAgent::ZONE).local(2026, 11, 20, 12, 0)

  # Answers with one status, remembers what was opened, and can do something while the page is being read.
  class Page
    attr_reader :opened
    def initialize(status = 200, &during) = (@status, @during, @opened = status, during, [])

    def get(url, **)
      @opened << url
      @during&.call
      DataQuality::Fetcher::Response.new(url:, kind: @status == 200 ? :ok : :blocked, status: @status, body: "", etag: nil, last_modified: nil, reason: "x",
        block_reference: nil, content_type: "text/html", truncated: false)
    end
  end

  setup do
    travel_to NOW
    ENV["SOCIAL_APPROVE_TOKEN_DIGEST"] = Digest::SHA256.hexdigest(TOKEN)
    Api::SocialApproval::RATE_LIMIT_STORE.clear
    @company = Organization.create!(name: "Acme Fission", slug: "acme-fission", verification_status: "verified", verified_by: "human:tosin", verified_at: 1.year.ago)
    @post = SocialPost.create!(platform: "x", status: "drafted", subject: @company, text: "Approved words", link: "https://nuclear-directory.org/companies/acme-fission", source_url: OLD,
      send_on: "2026-11-24", approved_sha256: "a" * 64, reason: "#{SocialPost::GRADED} GTM, Founder, DQ")
    SocialAgent::SourceChange.fetcher = @page = Page.new
  end

  teardown do
    ENV.delete("SOCIAL_APPROVE_TOKEN_DIGEST")
    SocialAgent::SourceChange.fetcher = nil
  end

  def approve(url = NEW, post: @post)
    SocialApproval.create!(platform: "x", slug: "acme-fission", approved_by: "agent:data-quality", sha256: Digest::SHA256.hexdigest("#{post.approved_sha256}\n#{url}"))
  end

  def change(url = NEW, id: @post.id, token: TOKEN)
    Api::SocialApproval::RATE_LIMIT_STORE.clear
    post api_social_approved_draft_source_path(id), params: { source_url: url }, headers: { "Authorization" => "Bearer #{token}" }, as: :json
  end

  def assert_refused(code)
    assert_response :unprocessable_entity
    assert_equal [ code ], response.parsed_body["codes"]
    assert_equal [ OLD, [] ], @post.reload.values_at(:source_url, :source_changes)
  end

  test "with Data Quality's yes and a page that opens, only the address changes and the old one is kept" do
    approve
    before = @post.reload.attributes.except("source_url", "source_changes", "updated_at")
    change

    assert_response :success
    assert_equal({ "id" => @post.id, "source_url" => NEW, "previous_source_url" => OLD }, response.parsed_body)
    assert_equal [ NEW ], @page.opened
    assert_equal before, @post.reload.attributes.except("source_url", "source_changes", "updated_at")
    assert_equal NEW, @post.source_url
    assert_equal [ { "from" => OLD, "to" => NEW, "by" => "agent:gtm", "at" => NOW.utc.iso8601 } ], @post.source_changes

    get api_social_approved_drafts_path, headers: { "Authorization" => "Bearer #{TOKEN}" }
    assert_equal NEW, response.parsed_body["queue"].sole["source_url"]
  end

  test "without Data Quality's yes for this address on this wording, nothing is opened or changed" do
    approve("https://example.org/another-page")
    change
    assert_refused "dq_approval"

    # A yes for the same address on other words doesn't count.
    @post.dup.tap { |other| other.approved_sha256 = "b" * 64 }.then { |other| approve(post: other) }
    change
    assert_refused "dq_approval"
    assert_empty @page.opened
  end

  test "a page the server can't open is refused with its status" do
    approve
    SocialAgent::SourceChange.fetcher = Page.new(403)
    change
    assert_refused "source_unreachable"
    assert_includes response.parsed_body["errors"].sole, "(403)"
  end

  test "only an approved post still waiting, before its day" do
    approve
    { { status: "queued" } => "not_waiting", { status: "posted" } => "not_waiting", { status: "cancelled", send_on: nil } => "not_waiting",
      { approved_sha256: nil } => "not_waiting", { send_on: NOW.to_date } => "too_late" }.each do |attrs, code|
      was = @post.reload.attributes.slice("status", "send_on", "approved_sha256")
      @post.update!(attrs)
      change
      assert_refused code
      @post.update!(was)
    end
    assert_empty @page.opened
  end

  test "a post taken out or sent while the page was being opened is left alone" do
    approve
    SocialAgent::SourceChange.fetcher = Page.new { SocialPost.where(id: @post.id).update_all(status: "sending") }
    change
    assert_refused "not_waiting"
  end

  test "a page slow enough for the post's day to come changes nothing" do
    approve
    SocialAgent::SourceChange.fetcher = Page.new { travel_to Time.find_zone(SocialAgent::ZONE).local(2026, 11, 24, 0, 1) }
    change
    assert_refused "too_late"
  end

  test "an answer that can't be read is a refusal, not an error" do
    approve
    SocialAgent::SourceChange.fetcher = Page.new { raise Net::HTTPBadResponse, "wrong status line" }
    change
    assert_refused "source_unreachable"
    assert_not_includes response.body, "wrong status line"
  end

  test "an address that isn't a full https one, or is the one it has, is refused" do
    [ "", "http://example.org/new-page", "example.org", "https://", "https://user:pass@example.org/", "https://example.org/#{'a' * 2_000}", "https://exa mple.org" ].each do |url|
      change(url)
      assert_refused "source_url"
    end
    change(OLD)
    assert_refused "same_source"
    assert_empty @page.opened
  end

  test "GTM's token only, and a post that exists" do
    approve
    change(token: "wrong")
    assert_response :unauthorized
    change(id: 0)
    assert_response :not_found
    assert_equal OLD, @post.reload.source_url
  end
end
