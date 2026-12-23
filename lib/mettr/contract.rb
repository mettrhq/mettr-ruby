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
    PROXY_TYPES = %w[pageview event error engagement vital presence].freeze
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

    # A quick filter held to the list of bots mettr's door knows, so people's
    # requests stay home; mettr names the crawler. Long: the client keeps each
    # user agent's answer (crawler?). Single quotes keep each \b as written.
    CRAWLER_PATTERN = Regexp.new(
      "(?:^|[^c]u|[^u])bot|crawl|rowler|spider|slurp|facebookexternalhit|facebookcatalog|embedly|iframely" \
      "|whatsapp|perplexity|chatgpt|claude|anthropic|cohere|diffbot|bytespider|meta-external|uptime|pingdom" \
      "|statuscake|site24x7|checkly|screaming frog|feed|rss|monitor|check|fetch|(?:^|[^m])scan|scrap" \
      "|validator|health|inspect|probe|preview|proxy|agent|research|analy[sz]|audit|exporter|prerender" \
      '|thumbnail|favicon|-user\b|-extended|-ai\b|index|grabber|parser|[-:]search\b|search ?console' \
      "|mnogosearch|searcher|synthetic|nagios|prometheus|grafana|wordpress|google-|gemini|mistral|devin" \
      '|manus|kimi|archive|dcv|verif|ssl|security|masscan|zgrab|gobuster|httpx|colly|scrapy|heritrix|\bk6\b' \
      "|apachebench|wappalyzer|builtwith|gtmetrix|siteimprove|sitebulb|seobility|seokicks|sistrix|backlink" \
      "|link ?checker|linkwalker|catchpoint|dynatrace|ruxit|thousandeyes|munin|collectd|prtg|nodeping" \
      "|httpmon|yottaa|uptimia|montastic|mshots|xenforo|yourls|matomo|phpmyadmin|tineye|grammarly|asana" \
      "|bluesky|friendica|castopod|substack|bloglovin|bloglines|netvibes|feedly|inoreader|simplepie|magpie" \
      "|freshrss|tiny tiny|commafeed|meltwater|muckrack|sprinklr|datanyze|dataprovider|lycos|startpagina" \
      "|wikido|pagepeeker|webthumbnail|miniature|shopalike|shopwiki|amzn|novaact|buyforme|copilot" \
      "|character-ai|phantomas|spinn3r|sitesucker|detectify|assetnote|recordedfuture|valimail|paypal ipn" \
      "|seekport|mixnode|webmon|browsershots|twingly|opengraph|img2dataset|whatcms|hypestat|marketgoo" \
      "|wpmu dev|ezgif|functionize|-google|owler|lookup|domain|measurement|detector|dummy connection|bubing" \
      "|webzio|sparkler|nuzzel|blogtrottr|bazqux|addthis|arachni|l9tcpid|l9explore|xpanse|barracuda" \
      "|clickagy|workona|apps script|ltx71|riddler|adbeat|dataxu|pingadmin|webdatastats|cincraw|abonti" \
      "|internetmeasurement|adstxt|macocu|pigafetta|cotoyogi|sbider|imagesift|evc-batch|ezooms|kouio|wotbox" \
      "|vagabondo|tracemyfile|brandverity|emailwolf|hackermention|htmlyse|fontradar|copyvio|rootevidence" \
      "|prorata|poggio|googleother|yandex|qwantify|yeti|mastodon",
      Regexp::IGNORECASE
    )

    # User agents whose crawler? answer a client keeps.
    CRAWLER_ANSWERS = 1024

    # Cloudflare's addresses, from cloudflare.com/ips (October 2026).
    CLOUDFLARE = %w[
      173.245.48.0/20 103.21.244.0/22 103.22.200.0/22 103.31.4.0/22 141.101.64.0/18
      108.162.192.0/18 190.93.240.0/20 188.114.96.0/20 197.234.240.0/22 198.41.128.0/17
      162.158.0.0/15 104.16.0.0/13 104.24.0.0/14 172.64.0.0/13 131.0.72.0/22
      2400:cb00::/32 2606:4700::/32 2803:f800::/32 2405:b500::/32 2405:8100::/32
      2a06:98c0::/29 2c0f:f248::/32
    ].freeze

    # Carries the visitor's place from a Cloudflare Worker to the app behind it.
    PLACE_HEADER = "Mettr-Place"
  end
end
