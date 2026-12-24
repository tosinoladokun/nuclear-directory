require "test_helper"

class Api::DqWebsiteClaimsTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  TOKEN = "dq-test-token".freeze
  AUTH = { "Authorization" => "Bearer #{TOKEN}" }.freeze
  PAGE_URL = "https://moltexenergyltd.com/".freeze
  QUOTE = 'href="https://www.moltexenergy.com/"'.freeze

  setup do
    ENV["DQ_AGENT_TOKEN_DIGEST"] = Digest::SHA256.hexdigest(TOKEN)
    @company = Organization.create!(name: "Moltex Energy", website: PAGE_URL, domain: "moltexenergyltd.com", verification_status: "verified", verified_by: "human:tosin")
    @page = Source.create!(url: PAGE_URL, source_kind: "company_pages", crawl_status: "ok", content_text: %(<a #{QUOTE}>Moltex</a>), content_sha256: "a")
  end
  teardown do
    ENV.delete("DQ_AGENT_TOKEN_DIGEST")
    Api::DqAgent::RATE_LIMIT_STORE.clear
  end

  def propose(**over) = post(api_dq_website_claims_path, params: { id: @company.id, website: "https://www.moltexenergy.com", source_url: PAGE_URL, quote: QUOTE, **over }, as: :json, headers: AUTH)

  test "needs the token" do
    post api_dq_website_claims_path, params: { id: @company.id }, as: :json
    assert_response :unauthorized
  end

  test "proposes a website claim on a stored page, changing nothing, and queues the pipeline" do
    assert_enqueued_jobs 1, only: DataQuality::RunJob do
      propose
    end
    assert_response :success
    claim = Candidate.find(response.parsed_body["claim_id"])
    assert_equal({ "name" => "Moltex Energy", "website" => "https://www.moltexenergy.com" }, claim.payload)
    assert_equal "new", claim.status
    assert_equal @page, claim.source
    assert_equal PAGE_URL, @company.reload.website, "the owner decides"

    propose
    assert_response :unprocessable_content
    assert_match(/already proposed/, response.parsed_body["error"])
  end

  test "refuses what it can't back" do
    propose(website: "http://www.moltexenergy.com")
    assert_match(/https home page/, response.parsed_body["error"])
    propose(website: PAGE_URL)
    assert_match(/already its website/, response.parsed_body["error"])
    propose(source_url: "https://elsewhere.example/")
    assert_match(/stored/, response.parsed_body["error"])
    propose(quote: "Moltex is great")
    assert_match(/quote must name/, response.parsed_body["error"])
    propose(id: 999_999)
    assert_match(/no live or pending/, response.parsed_body["error"])
    propose(id: "12abc")
    assert_response :unprocessable_content
    assert_equal 0, Candidate.count
  end
end
