# frozen_string_literal: true

require_relative "test_helper"
require "rack/test"

class McpTest < Minitest::Test
  include ClientHelpers
  include Rack::Test::Methods

  UA = "Claude-User (claude-code/2.1; +https://support.anthropic.com/)"
  META = {"_meta" => {
    "io.modelcontextprotocol/clientInfo" => {"name" => "claude-ai", "version" => "1.0.0"},
    "io.modelcontextprotocol/protocolVersion" => "2026-07-28"
  }}.freeze

  # Answers each call as told by the test: @answer is [status, headers, body].
  def setup
    super
    Mettr.reset!
    @mettr = client(random: -> { 0.0 })
    @answer = [200, {"content-type" => "application/json"}, [answer]]
    @options = {}
    @seen = nil
  end

  def teardown
    super
    Mettr.reset!
  end

  # rack-test keeps one app a test: this one builds the stack again once the options change.
  def app
    ->(env) { (@stack ||= stack).call(env) }
  end

  def use(**options)
    @options = options
    @stack = nil
  end

  def stack
    server = lambda do |env|
      @seen = env["rack.input"]&.read
      raise KeyError, "secret" if env["HTTP_X_BOOM"]

      @answer
    end

    Mettr::Rack.new(Mettr::Mcp.new(server, client: @mettr, **@options), client: @mettr)
  end

  def rpc(method, params = {}, id = 1)
    {"jsonrpc" => "2.0", "id" => id, "method" => method, "params" => params}
  end

  def answer(id = 1, result = {"content" => []})
    JSON.generate({"jsonrpc" => "2.0", "id" => id, "result" => result})
  end

  def call(body, headers = {}, path: "/mcp")
    header "User-Agent", UA
    headers.each { |name, value| header name, value }
    post path, JSON.generate(body), "CONTENT_TYPE" => "application/json"
    last_response.body
    @mettr.flush
    events = @transport.events
    @transport.sent.clear
    events
  end

  def test_sends_a_tool_call_with_its_client_outcome_and_time_never_what_it_carried
    use(user: ->(_env) { 7 })
    events = call(rpc("tools/call", {"name" => "validate_xml", "arguments" => {"xml" => "<secret/>"}, **META}))

    assert_equal [{
      "type" => "event", "name" => "mcp.tool", "user_id" => "7",
      "props" => {
        "tool" => "validate_xml", "client" => "claude-ai", "client_version" => "1.0.0",
        "protocol" => "2026-07-28", "outcome" => "ok", "duration_ms" => 0
      }
    }], events.map { |event| event.merge("props" => event["props"].merge("duration_ms" => 0)) }
    refute_includes JSON.generate(events), "secret"
    assert_includes @seen, "<secret/>", "the server still reads the body"
  end

  def test_names_each_kind_of_call_and_leaves_lists_pings_and_notifications_out
    events = call([
      rpc("server/discover", META, 1),
      rpc("resources/read", {"uri" => "docs://schemas/ubl?token=abc#part", **META}, 2),
      rpc("prompts/get", {"name" => "review", **META}, 3),
      rpc("tools/list", META, 4),
      rpc("ping", {}, 5),
      {"jsonrpc" => "2.0", "method" => "notifications/initialized"},
      "not a message",
      rpc("tools/call", {"name" => ""}, 6)
    ])

    assert_equal %w[mcp.connect mcp.resource mcp.prompt mcp.tool], events.map { |event| event["name"] }
    assert_equal "docs://schemas/ubl", events[1]["props"]["resource"]
    assert_equal "review", events[2]["props"]["prompt"]
    refute events[3]["props"].key?("tool")
  end

  def test_sends_nothing_for_other_requests_and_never_a_crawl_or_timing_for_the_path
    header "User-Agent", UA
    get "/mcp"
    post "/mcp", "not json"
    post "/mcp", JSON.generate(rpc("tools/list"))
    post "/elsewhere", JSON.generate(rpc("tools/call", {"name" => "a"}))
    @mettr.flush

    assert_equal [["crawl", nil], ["event", "response_time"]], @transport.events.map { |event| [event["type"], event["name"]] }
  end

  def test_tells_a_tools_own_error_keeping_its_message_only_when_told_to
    [false, true].each do |errors|
      use(errors: errors)
      @answer = [200, {}, [answer(1, {"isError" => true, "content" => [{"type" => "text", "text" => "  Schema missing.  "}]})]]
      first = call(rpc("tools/call", {"name" => "a"})).first
      @answer = [200, {}, [answer(1, {"isError" => true})]]
      second = call(rpc("tools/call", {"name" => "a"})).first

      assert_equal "tool_error", first["props"]["outcome"]
      assert_equal(errors ? "Schema missing." : "-", first["props"].fetch("error", "-"))
      refute second["props"].key?("error")
    end
  end

  def test_tells_a_json_rpc_error_by_its_code_and_status
    use(errors: true)
    @answer = [400, {}, [JSON.generate({"jsonrpc" => "2.0", "id" => 1, "error" => {"code" => -32602, "message" => "x" * 300}})]]
    first = call(rpc("tools/call", {"name" => "a"})).first
    @answer = [200, {}, ['{"jsonrpc":"2.0","id":1,"error":{"code":"odd","message":"   "}}']]
    second = call(rpc("tools/call", {"name" => "a"})).first

    assert_equal({"outcome" => "error", "status" => 400, "error_code" => -32602}, first["props"].slice("outcome", "status", "error_code"))
    assert_equal 200, first["props"]["error"].length
    assert_equal "error", second["props"]["outcome"]
    assert_empty second["props"].slice("error_code", "error", "status")
  end

  def test_tells_a_call_refused_at_the_door
    {401 => "sign_in", 403 => "forbidden", 429 => "throttled", 502 => "failed"}.each do |status, outcome|
      @answer = [status, {}, [""]]
      event = call(rpc("initialize", {"clientInfo" => {"name" => "claude-ai", "version" => "0.1"}, "protocolVersion" => "2025-06-18"})).first

      assert_equal "mcp.connect", event["name"]
      assert_equal({"client" => "claude-ai", "client_version" => "0.1", "protocol" => "2025-06-18", "outcome" => outcome, "status" => status},
        event["props"].slice("client", "client_version", "protocol", "outcome", "status"))
    end
  end

  def test_reads_a_streamed_answer_and_goes_without_an_outcome_when_it_cannot
    @answer = [200, {"Content-Type" => ["text/event-stream"]}, [": ping\r\n\r\n", "event: message\r\ndata: #{answer(1, {"isError" => true})}\r\n\r\n"]]
    streamed = call(rpc("tools/call", {"name" => "a"})).first
    @answer = [200, {}, ["not json"]]
    unread = call(rpc("tools/call", {"name" => "a"})).first
    @answer = [200, {}, ['[1, {"id": 9, "result": {}}]']]
    other = call(rpc("tools/call", {"name" => "a"})).first
    @answer = [200, {}, ->(stream) { stream.close }]
    streaming = call(rpc("tools/call", {"name" => "a"})).first

    assert_equal "tool_error", streamed["props"]["outcome"]
    refute unread["props"].key?("outcome")
    refute other["props"].key?("outcome")
    refute streaming["props"].key?("outcome")
  end

  def test_counts_a_call_the_server_raised_on_and_raises_it_again
    header "X-Boom", "1"
    assert_raises(KeyError) { call(rpc("tools/call", {"name" => "a"})) }
    @mettr.flush

    assert_equal [["mcp.tool", "failed", 500], ["exception", nil, nil]],
      @transport.events.map { |event| [event["name"], event.dig("props", "outcome"), event.dig("props", "status")] }
  end

  def test_reads_no_more_of_a_long_answer_than_it_needs_and_closes_it
    closed = []
    chunks = [" " * Mettr::Mcp::MAX_ANSWER, answer(1, {"isError" => true})]
    long = Object.new
    long.define_singleton_method(:each) { |&block| chunks.each(&block) }
    long.define_singleton_method(:close) { closed << true }
    @answer = [200, {}, long]

    event = call(rpc("tools/call", {"name" => "a"})).first

    assert_equal [true], closed
    refute event["props"].key?("outcome")
  end

  def test_takes_a_request_with_no_body
    server = Mettr::Mcp.new(->(env) { [200, {}, [env["rack.input"].read]] }, client: @mettr)
    env = Rack::MockRequest.env_for("/mcp", method: "POST")
    env.delete("rack.input")

    status, = server.call(env)

    assert_equal 200, status
  end

  def test_remembers_an_older_client_by_its_session_sending_a_hash_of_it_never_the_session
    @answer = [200, {"Mcp-Session-Id" => "session-1"}, [answer]]
    connect = call(rpc("initialize", {"clientInfo" => {"name" => "Cursor", "version" => "1.7"}, "protocolVersion" => "2025-06-18"})).first
    @answer = [200, {}, [answer]]
    tool = call(rpc("tools/call", {"name" => "a"}), {"Mcp-Session-Id" => "session-1", "MCP-Protocol-Version" => "2025-06-18"}).first

    [connect, tool].each do |event|
      assert_equal({"client" => "Cursor", "client_version" => "1.7", "protocol" => "2025-06-18", "session" => Digest::SHA256.hexdigest("session-1")},
        event["props"].slice("client", "client_version", "protocol", "session"))
    end
    refute_includes JSON.generate([connect, tool]), "session-1"
  end

  def test_remembers_only_so_many_sessions
    mcp = Mettr::Mcp.new(nil, client: @mettr)
    env = ->(session) { {"HTTP_MCP_SESSION_ID" => session, "HTTP_USER_AGENT" => UA} }

    (0..Mettr::Mcp::SESSIONS).each do |n|
      mcp.send(:event, rpc("initialize", {"clientInfo" => {"name" => "client-#{n}"}}), env.call(n.to_s), 200, {}, 1.0, n.to_s)
    end
    mcp.send(:event, rpc("initialize", {"clientInfo" => {"name" => "client-1"}}), env.call("1"), 200, {}, 1.0, "1")

    assert_equal "Claude-User", mcp.send(:event, rpc("tools/call", {"name" => "a"}), env.call("0"), 200, {}, 1.0, "0")["props"]["client"]
    assert_equal "client-1", mcp.send(:event, rpc("tools/call", {"name" => "a"}), env.call("1"), 200, {}, 1.0, "1")["props"]["client"]
  end

  def test_names_a_client_that_never_said_by_its_user_agents_first_word_or_not_at_all
    named = call(rpc("tools/call", {"name" => "a", "_meta" => {"io.modelcontextprotocol/clientInfo" => {"name" => ""}}})).first
    none = call(rpc("tools/call", {"name" => "a"}), {"User-Agent" => nil}).first

    assert_equal "Claude-User", named["props"]["client"]
    refute none["props"].key?("client")
  end

  def test_reads_the_user_and_staff_from_the_settings_or_warden
    Mettr.configure { |config| config.staff = ->(env) { env["HTTP_X_STAFF"] == "1" } }
    staff = call(rpc("tools/call", {"name" => "a"}), {"X-Staff" => "1"})
    header "X-Staff", nil

    warden = Struct.new(:user).new(Struct.new(:id).new(42))
    header "User-Agent", UA
    post "/mcp", JSON.generate(rpc("tools/call", {"name" => "a"})), "warden" => warden
    @mettr.flush
    signed_in = @transport.events.first
    @transport.sent.clear

    Mettr.configure { |config| config.user = ->(_env) { "u-1" } }
    configured = call(rpc("tools/call", {"name" => "a"})).first

    assert_empty staff
    assert_equal "42", signed_in["user_id"]
    assert_equal "u-1", configured["user_id"]
  end

  def test_matches_its_path_by_a_pattern_or_every_request
    use(path: %r{\A/servers/\w+\z})
    assert_equal 1, call(rpc("tools/call", {"name" => "a"}), path: "/servers/xml").size

    use(path: nil)
    assert_equal 1, call(rpc("tools/call", {"name" => "a"}), path: "/anything").size
  end

  def test_counting_never_stands_in_the_calls_way
    use(user: ->(_env) { raise "broken" })
    events = call(rpc("tools/call", {"name" => "a"}))

    assert_equal 200, last_response.status
    assert_empty events
  end

  def test_uses_the_apps_client_by_default
    Mettr.configure { |config| config.options = {secret_key: "sk_test", enabled: true, flush_interval: 0, transport: @transport} }
    server = Mettr::Mcp.new(->(_env) { @answer })

    status, _, body = server.call(Rack::MockRequest.env_for("/mcp", method: "POST", input: JSON.generate(rpc("tools/call", {"name" => "a"}))))
    body.each { |_chunk| nil }
    body.close
    body.close
    Mettr.client.flush

    assert_equal 200, status
    assert_equal ["mcp.tool"], @transport.events.map { |event| event["name"] }
  end
end
