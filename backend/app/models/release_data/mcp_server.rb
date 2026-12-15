# The release tools offered over MCP (#1058). A server is built for each
# request: the transport is stateless, so there is nothing to keep between them.
module ReleaseData::McpServer
  INSTRUCTIONS = "Read-only facts about the US nuclear supply chain from Nuclear Directory's open dataset. Every answer names the release it " \
    "comes from; it can be up to a month behind nuclear-directory.org. Give any count with the version and date of the release it comes from. Cite the record's url, the credit line and the release's DOI. If something isn't found, " \
    "say it isn't in the directory rather than guessing.".freeze

  # client: who is asking, when the request doesn't say so itself.
  def self.build(client:)
    server = MCP::Server.new(name: "nuclear-directory", title: "Nuclear Directory", version: "1.0.0", instructions: INSTRUCTIONS, capabilities: { tools: {} })
    ReleaseData::Tools.all.each do |tool|
      server.define_tool(name: tool::NAME, title: tool::TITLE, description: tool::DESCRIPTION, input_schema: tool.schema,
        annotations: { title: tool::TITLE, read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false }) do |server_context:, **arguments|
        ReleaseData::McpServer.answer(tool::NAME, arguments, client: server_context.client_info&.then { |info| info[:name] } || client)
      end
    end
    server
  end

  def self.answer(name, arguments, client:)
    result = ReleaseData::Tools.call(name, arguments)
    track(name, arguments, client:, results: result[:total] || result[:groups]&.size || 1)
    MCP::Tool::Response.new([ { type: "text", text: JSON.generate(result) } ], structured_content: result)
  rescue ReleaseData::Tools::Refused, ReleaseData::Unavailable => error
    track(name, arguments, client:, results: 0)
    MCP::Tool::Response.new([ { type: "text", text: error.message } ], error: true)
  rescue StandardError => error
    Rails.error.report(error, handled: true)
    MCP::Tool::Response.new([ { type: "text", text: "Something went wrong answering that." } ], error: true)
  end

  # An email address or a phone number: a search holding one isn't recorded.
  PERSONAL = /@|\d[\d\s().+-]{7,}\d/

  # Anonymous, as every event: the tool, how much it found and the client's
  # name; a company search's words, normalized as site search is.
  def self.track(tool, arguments, client:, results:)
    query = (Analytics.normalize_query(arguments[:query]) if tool == ReleaseData::Tools::SearchCompanies::NAME)
    query = nil if query&.match?(PERSONAL)
    Analytics.capture("mcp_tool_called", { tool:, results:, client: client.to_s.first(60).presence, query: }.compact)
  end
end
