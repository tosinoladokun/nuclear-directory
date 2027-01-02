require "test_helper"
require_relative "../test_helpers/release_test_helper"

# #1058: POST /mcp, the MCP server over Streamable HTTP.
class McpTest < ActionDispatch::IntegrationTest
  include ReleaseTestHelper

  Recorder = Struct.new(:events) do
    def capture(**event) = events << event
  end

  setup do
    ReleaseData.reset!
    McpController::RATE_LIMIT_STORE.clear
    stub_release
    @events = []
    @client = Analytics.client
    Analytics.client = Recorder.new(@events)
  end

  teardown do
    Analytics.client = @client
    ReleaseData.reset!
  end

  def rpc(method, params = {}, id: 1)
    post "/mcp", params: JSON.generate(jsonrpc: "2.0", id:, method:, params:),
      headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream", "User-Agent" => "claude-code/2.0".b } # binary, as Puma gives it
    JSON.parse(response.body) if response.media_type == "application/json"
  end

  def call_tool(name, arguments) = rpc("tools/call", { name:, arguments: })["result"]

  test "an agent initializes, sees five read-only tools and calls one, with no session or cookie" do
    body = rpc("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "claude-ai", version: "1" } })
    assert_response :success
    assert_equal "nuclear-directory", body.dig("result", "serverInfo", "name")
    assert_equal [ "tools" ], body.dig("result", "capabilities").keys
    assert_nil response.headers["Mcp-Session-Id"]
    assert_nil response.headers["Set-Cookie"]

    tools = rpc("tools/list")["result"]["tools"]
    assert_equal %w[search_companies get_company list_facilities get_facility get_summary], tools.map { |tool| tool["name"] }
    # The Connectors Directory wants a title and these hints on every tool.
    tools.each do |tool|
      assert_predicate tool["title"], :present?, tool["name"]
      assert_equal [ tool["title"], true, false ], tool["annotations"].values_at("title", "readOnlyHint", "destructiveHint"), tool["name"]
    end
    assert tools.all? { |tool| tool.dig("annotations", "readOnlyHint") && tool["description"].present? }

    result = call_tool("search_companies", { query: "  Centrus " })
    assert_not result["isError"]
    assert_equal "centrus", result.dig("structuredContent", "companies", 0, "slug")
    assert_equal result["structuredContent"], JSON.parse(result.dig("content", 0, "text"))
    assert_equal "2026.12", result.dig("structuredContent", "release", "version")
    assert_nil response.headers["Set-Cookie"]
  end

  test "bad calls get plain messages, never a stack trace" do
    assert_equal "No company with slug nobody. Try search_companies.", call_tool("get_company", { slug: "nobody" }).dig("content", 0, "text")
    assert call_tool("get_summary", { group_by: "colour" })["isError"]
    assert call_tool("search_companies", { queryy: "x" })["isError"]
    assert call_tool("get_company", {})["isError"]
    assert rpc("tools/call", { name: "delete_everything", arguments: {} })["error"]
    assert_no_match(/app\/models|\.rb:/, response.body)

    stub_request(:get, ReleaseData::LATEST_URL).to_return(status: 500)
    ReleaseData.reset!
    assert_match "can't be loaded right now", call_tool("get_summary", { group_by: "state" }).dig("content", 0, "text")
  end

  test "each call is counted anonymously, with the tool, how much it found and the client" do
    call_tool("search_companies", { query: " TRISO-X " })
    call_tool("get_facility", { slug: "plant-vogtle" })
    assert_equal [ "mcp_tool_called" ] * 2, @events.map { |e| e[:event] }
    search, facility = @events.map { |e| e[:properties] }
    assert_equal [ "search_companies", 1, "claude-code", "triso-x" ], search.values_at("tool", "results", "client", "query")
    assert_equal [ "get_facility", 1, nil ], facility.values_at("tool", "results", "query")
    assert_equal [ Analytics::DISTINCT_ID ], @events.map { |e| e[:distinct_id] }.uniq
    assert @events.all? { |e| e[:properties]["$ip"].nil? }
  end

  test "an oversized request is refused before Rails reads it, by any form of the path or without a length" do
    processed = 0
    ActiveSupport::Notifications.subscribed(->(*) { processed += 1 }, "start_processing.action_controller") do
      [ "/mcp", "/mcp/", "//mcp" ].each do |path|
        post path, params: JSON.generate(jsonrpc: "2.0", id: 1, method: "ping", params: { pad: "x" * 20_000 }),
          headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream" }
        assert_response :content_too_large, path
      end
    end
    assert_equal 0, processed

    reached = []
    limit = McpBodyLimit.new(->(env) { reached << env["rack.input"].read; [ 200, {}, [] ] })
    chunked = ->(bytes) { limit.call("PATH_INFO" => "/mcp", "rack.input" => StringIO.new("x" * bytes)).first }
    assert_equal [ 413, 200 ], [ chunked.(McpBodyLimit::MAX_BYTES + 1), chunked.(10) ]
    assert_equal [ "x" * 10 ], reached
  end

  test "a search holding an email address or a phone number isn't recorded" do
    [ "jane.doe@example.com", "call 415-555-0100", "555-0100", "415\u2013555\u20130100", "triso-x 2026" ].each { |query| call_tool("search_companies", { query: }) }
    assert_equal [ nil, nil, nil, nil, "triso-x 2026" ], @events.map { |event| event[:properties]["query"] }
  end

  test "an email address in the client's name isn't recorded, and an IPv6 block (/64) has one count" do
    post_as = ->(agent, ip) do
      post "/mcp", params: JSON.generate(jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "search_companies", arguments: { query: "triso" } }),
        headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream", "User-Agent" => agent, "REMOTE_ADDR" => ip }
    end
    post_as.("jane@example.com script", "2001:db8:1:2::1")
    assert_nil @events.sole[:properties]["client"]
    (McpController::RATE_LIMIT - 1).times { |n| post_as.("claude-code/2.0", "2001:db8:1:2::a#{n}") }
    assert_response :success
    post_as.("claude-code/2.0", "2001:db8:1:2::ffff")
    assert_response :too_many_requests
  end

  test "it has its own per-IP limit, takes only POST, and refuses an oversized request" do
    get "/mcp"
    assert_response :method_not_allowed
    rpc("tools/call", { name: "search_companies", arguments: { query: "x" * 20_000 } })
    assert_response :content_too_large

    McpController::RATE_LIMIT_STORE.clear
    McpController::RATE_LIMIT.times { rpc("ping") }
    assert_response :success
    rpc("ping")
    assert_response :too_many_requests
    assert_equal "60", response.headers["Retry-After"]
  end
end
