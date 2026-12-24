# frozen_string_literal: true

# EDC の MCP サーバの Ruby 試作を起動する（127.0.0.1 だけで待ち受ける）。
#   ruby mcp/prototype_rb/server.rb [--port 8766] [--daily-warn 500]
require "optparse"
require "rack"
require "rackup"
require "rackup/handler/webrick"
require_relative "lib/edc_mcp"

opts = { port: 8766, daily_warn: 500 }
OptionParser.new do |o|
  o.on("--port N", Integer) { opts[:port] = _1 }
  o.on("--daily-warn N", Integer, "1 日に読む症例数の警告の目安") { opts[:daily_warn] = _1 }
end.parse!

app, metadata = EdcMcp.build_app(port: opts[:port], daily_warn: opts[:daily_warn])
warn "DaybrAIk MCP（Ruby 試作）: http://127.0.0.1:#{opts[:port]}/mcp  メタデータ: #{metadata.well_known_url}"
Rackup::Handler::WEBrick.run(app, Host: "127.0.0.1", Port: opts[:port], AccessLog: [],
                                  Logger: WEBrick::Log.new($stderr, WEBrick::Log::WARN))
