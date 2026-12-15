# /mcp is open to anyone (#1058), and Rails reads and parses a JSON body before
# any controller code runs, so its size is checked here, before Rails sees it
# (Copilot). Only that much is ever read, with or without a Content-Length.
class McpBodyLimit
  MAX_BYTES = 16.kilobytes

  def initialize(app)
    @app = app
  end

  def call(env)
    # The path as the router reads it: "/mcp/" and "//mcp" reach it too.
    return @app.call(env) unless ActionDispatch::Journey::Router::Utils.normalize_path(env["PATH_INFO"]) == "/mcp"
    return too_large if env["CONTENT_LENGTH"].to_i > MAX_BYTES

    body = env["rack.input"]&.read(MAX_BYTES + 1).to_s
    return too_large if body.bytesize > MAX_BYTES

    env["rack.input"] = StringIO.new(body.b)
    env["CONTENT_LENGTH"] = body.bytesize.to_s
    @app.call(env)
  end

  private
    def too_large = [ 413, { "content-type" => "text/plain; charset=utf-8" }, [ "Request too large\n" ] ]
end

Rails.application.config.middleware.insert_before Rack::MethodOverride, McpBodyLimit
