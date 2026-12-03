# frozen_string_literal: true

module Mettr
  # What every mettr SDK shares: the app's resources/sdk-contract.json, copied
  # to this repository's sdk-contract.json (test/contract_test.rb holds the
  # two together).
  module Contract
    DEFAULT_ENDPOINT = "https://mettr.app"

    PATHS = {
      events: "/api/v1/events",
      import: "/api/v1/import",
      subscriptions: "/api/v1/subscriptions",
      annotations: "/api/v1/annotations",
      script: "/script.js"
    }.freeze

    BATCH = 100
    IMPORT_BATCH = 1000
    SUBSCRIPTIONS_BATCH = 100
    MAX_PROPS = 30
    MAX_PROP_LENGTH = 500

    SUBSCRIPTION_STATUSES = %w[active trialing past_due paused canceled].freeze
    SUBSCRIPTION_INTERVALS = %w[day week month year].freeze

    PROXY_PATH = "_live"
    PROXY_MAX_BYTES = 65_536
    PROXY_MAX_EVENTS = 20
    PROXY_TYPES = %w[pageview event engagement vital presence].freeze
    PROXY_FIELDS = %w[type name url referrer props automated].freeze
    SCRIPT_CACHE_SECONDS = 3600
    SCRIPT_RETRY_SECONDS = 60

    # Calls to the customer's own MCP server (Mettr::Mcp).
    MCP_METHODS = {
      "initialize" => "mcp.connect",
      "server/discover" => "mcp.connect",
      "tools/call" => "mcp.tool",
      "resources/read" => "mcp.resource",
      "prompts/get" => "mcp.prompt"
    }.freeze
    MCP_PROPS = %w[tool resource prompt client client_version protocol outcome status duration_ms error_code error session].freeze
    MCP_OUTCOMES = %w[ok tool_error error sign_in forbidden throttled failed].freeze
    MCP_ERROR_LENGTH = 200
    MCP_META = {client_info: "io.modelcontextprotocol/clientInfo", protocol_version: "io.modelcontextprotocol/protocolVersion"}.freeze
    MCP_SESSION_HEADER = "Mcp-Session-Id"

    TIMEOUT_SECONDS = 3
    RESPONSE_TIME_SAMPLE = 0.05

    CRAWLER_PATTERN = Regexp.new(
      "bot|crawl|spider|slurp|facebookexternalhit|facebookcatalog|embedly|iframely|whatsapp|perplexity|chatgpt" \
      "|claude|anthropic|cohere|diffbot|bytespider|meta-external|uptime|pingdom|statuscake|site24x7|checkly" \
      "|screaming frog",
      Regexp::IGNORECASE
    )

    # Cloudflare's addresses, from cloudflare.com/ips (October 2026).
    CLOUDFLARE = %w[
      173.245.48.0/20 103.21.244.0/22 103.22.200.0/22 103.31.4.0/22 141.101.64.0/18
      108.162.192.0/18 190.93.240.0/20 188.114.96.0/20 197.234.240.0/22 198.41.128.0/17
      162.158.0.0/15 104.16.0.0/13 104.24.0.0/14 172.64.0.0/13 131.0.72.0/22
      2400:cb00::/32 2606:4700::/32 2803:f800::/32 2405:b500::/32 2405:8100::/32
      2a06:98c0::/29 2c0f:f248::/32
    ].freeze
  end
end
