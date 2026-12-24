require "test_helper"

class Api::DqEnrichTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  TOKEN = "dq-test-token".freeze
  AUTH = { "Authorization" => "Bearer #{TOKEN}" }.freeze

  setup do
    ENV["DQ_AGENT_TOKEN_DIGEST"] = Digest::SHA256.hexdigest(TOKEN)
    @company = Organization.create!(name: "Acme Fission", website: "https://www.acmefission.com/", domain: "acmefission.com", verification_status: "pending")
  end
  teardown do
    ENV.delete("DQ_AGENT_TOKEN_DIGEST")
    Api::DqAgent::RATE_LIMIT_STORE.clear
  end

  test "needs the token" do
    assert_no_enqueued_jobs { post api_dq_enrich_path, params: { ids: [ @company.id ] }, as: :json }
    assert_response :unauthorized
    post api_dq_enrich_path, params: { ids: [ @company.id ] }, as: :json, headers: { "Authorization" => "Bearer wrong" }
    assert_response :unauthorized
    assert_nil @company.reload.enrich_requested_at
  end

  test "asks for the pages the way the button does, and queues one read" do
    assert_enqueued_jobs 1, only: DataQuality::RunJob do
      post api_dq_enrich_path, params: { ids: [ @company.id ] }, as: :json, headers: AUTH
    end
    assert_response :success
    assert_equal [ { "id" => @company.id, "name" => "Acme Fission", "ok" => true, "status" => "queued" } ], response.parsed_body["results"]
    assert @company.reload.enrich_requested_at
    assert @company.enrich_deep
    assert_equal "dq", @company.enrich_requested_by, "its findings show in Today too"
  end

  test "a company that can't be read says why, and the others still go" do
    bare = Organization.create!(name: "Bare Co", website: "bare.example", verification_status: "pending")
    sitless = Organization.create!(name: "Siteless Co", verification_status: "pending")
    rejected = Organization.create!(name: "Gone Co", website: "https://gone.example/", verification_status: "rejected", verified_by: "human:tosin")
    post api_dq_enrich_path, params: { ids: [ bare.id, @company.id, rejected.id, 0, sitless.id ] }, as: :json, headers: AUTH
    results = response.parsed_body["results"].index_by { |row| row["id"] }
    assert_match "full https", results[bare.id]["error"]
    assert results[sitless.id]["ok"], "no website: queued for a search for its site (#1084)"
    assert sitless.reload.enrich_requested_at
    assert results[@company.id]["ok"]
    assert_match "no live or pending company", results[rejected.id]["error"]
    assert_equal false, results[0]["ok"]
    assert_nil bare.reload.enrich_requested_at
  end

  test "at most 5 companies a call, and nothing is asked past that" do
    ids = Array.new(6) { |n| Organization.create!(name: "Co #{n}", website: "https://co#{n}.example/", verification_status: "pending").id }
    assert_no_enqueued_jobs { post api_dq_enrich_path, params: { ids: }, as: :json, headers: AUTH }
    assert_response :unprocessable_content
    assert_equal 0, Organization.where(id: ids).where.not(enrich_requested_at: nil).count

    post api_dq_enrich_path, params: { ids: ids.first(5) }, as: :json, headers: AUTH
    assert_response :success
    assert_equal 5, response.parsed_body["results"].count { |row| row["ok"] }
  end

  test "ids must be a list of numbers" do
    post api_dq_enrich_path, params: { ids: [] }, as: :json, headers: AUTH
    assert_response :unprocessable_content
    [ [ "x" ], @company.id, @company.id.to_s, [ "0#{@company.id}" ], [ "012" ], [ 1.5 ], [ nil ], [ true ] ].each do |ids|
      assert_no_enqueued_jobs { post api_dq_enrich_path, params: { ids: }, as: :json, headers: AUTH }
      assert_response :unprocessable_content, ids.inspect
    end
    assert_nil @company.reload.enrich_requested_at
  end
end
