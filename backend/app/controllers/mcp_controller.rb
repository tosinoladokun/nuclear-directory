# POST /mcp (#1058): the MCP server for AI agents, over Streamable HTTP,
# stateless. Read-only and open: no sign-in, session or cookie. It answers from
# the published dataset release held in memory, never the database. A request's
# size is capped before Rails reads it (McpBodyLimit).
class McpController < ActionController::API
  RATE_LIMIT = 60
  RATE_LIMIT_STORE = ActiveSupport::Cache::MemoryStore.new(size: 2.megabytes)

  # Kept by a hash of the IP, in this process's memory, like the snapshot's.
  rate_limit to: RATE_LIMIT, within: 1.minute, store: RATE_LIMIT_STORE,
    by: -> { Digest::SHA256.hexdigest("#{request.remote_ip}:#{Rails.application.secret_key_base}") },
    with: -> { head :too_many_requests, "Retry-After" => "60" }

  def handle
    # Rails checks the Host already, and there is no credential a web page
    # could borrow, so the transport's own Host and Origin check is off.
    transport = MCP::Server::Transports::StreamableHTTPTransport.new(ReleaseData::McpServer.build(client: client_name),
      stateless: true, enable_json_response: true, dns_rebinding_protection: false, serve_subscriptions_listen: false, max_request_bytes: McpBodyLimit::MAX_BYTES)
    status, headers, body = transport.handle_request(request)
    headers.each { |name, value| response.headers[name] = value }
    self.status = status
    self.response_body = body
  end

  private
    # The product name a client's User-Agent starts with, e.g. "claude-code".
    def client_name = request.user_agent.to_s[/\A[^\/\s]+/]
end
