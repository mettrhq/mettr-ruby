# frozen_string_literal: true

require_relative "test_helper"
require "rack/test"

class RackTest < Minitest::Test
  include ClientHelpers
  include Rack::Test::Methods

  APP = lambda do |env|
    case env["PATH_INFO"]
    when "/posts/1" then [200, {}, ["post"]]
    when "/boom" then raise KeyError, "secret"
    else [404, {}, ["nope"]]
    end
  end

  def setup
    super
    @mettr = client(random: -> { 0.0 })
    @options = {}
  end

  def app
    Mettr::Rack.new(APP, client: @mettr, **@options)
  end

  def test_sends_404s_crawls_exceptions_and_timings
    header "User-Agent", "Mozilla/5.0"
    get "/nope?x=1", {}, "REMOTE_ADDR" => "203.0.113.7", "HTTP_REFERER" => "http://example.org/docs", "warden" => Struct.new(:user).new(Struct.new(:id).new(42))
    header "User-Agent", "DuckDuckBot/1.1"
    get "/posts/1"
    header "User-Agent", nil
    assert_raises(KeyError) { get "/boom" }
    @mettr.flush

    assert_equal [
      ["error", "404", nil, "http://example.org/nope?x=1", "203.0.113.7", "42"],
      ["event", "response_time", {"ms" => 0, "route" => "(none)", "status" => 404}, "http://example.org/nope?x=1", "203.0.113.7", "42"],
      ["crawl", nil, {"status" => 200}, "http://example.org/posts/1", "127.0.0.1", nil],
      ["event", "response_time", {"ms" => 0, "route" => "(none)", "status" => 200}, "http://example.org/posts/1", "127.0.0.1", nil],
      ["error", "exception", {"class" => "KeyError"}, "http://example.org/boom", "127.0.0.1", nil],
      ["event", "response_time", {"ms" => 0, "route" => "(none)", "status" => 500}, "http://example.org/boom", "127.0.0.1", nil]
    ], untimed(@transport.events).map { |e| [e["type"], e["name"], e["props"], e["url"], e["ip"], e["user_id"]] }
    # The 404 goes with the page the visitor came from; its timing does not.
    assert_equal ["http://example.org/docs", nil], @transport.events.first(2).map { |e| e["referrer"] }
  end

  def test_serves_the_proxy
    @options = {staff: ->(_env) { false }, trust_forwarded: true}

    get "/_live/script.js"
    assert_equal [200, "/* s */", "public, max-age=3600"], [last_response.status, last_response.body, last_response.headers["cache-control"]]

    post "/_live/events", JSON.generate("key" => "pk_test", "type" => "pageview", "url" => "https://example.com/"),
      "HTTP_X_FORWARDED_FOR" => "198.51.100.9"
    assert_equal [202, {"accepted" => 1}], [last_response.status, JSON.parse(last_response.body)]

    post "/_live/events", "a" * 70_000
    assert_equal 413, last_response.status

    @mettr.flush
    assert_equal [{"type" => "pageview", "url" => "https://example.com/", "ip" => "198.51.100.9"}], @transport.events
  end

  def test_staff_send_nothing
    @options = {staff: ->(_env) { true }}
    get "/nope"
    @mettr.flush

    assert_empty @transport.sent
  end

  def test_leaves_the_path_to_the_app_without_a_proxy
    @mettr = client(proxy_path: nil)
    get "/_live/script.js"

    assert_equal "nope", last_response.body
  end

  def test_reads_https_and_the_host_from_forwarded_headers
    get "/nope", {}, "HTTP_X_FORWARDED_PROTO" => "https", "HTTP_X_FORWARDED_HOST" => "example.com", "HTTP_HOST" => nil
    @mettr.flush

    assert_equal "https://example.com/nope", @transport.events.first["url"]
  end

  def test_a_post_without_a_body_is_refused
    status, = Mettr::Rack.new(APP, client: @mettr).call({"REQUEST_METHOD" => "POST", "PATH_INFO" => "/_live/events"})

    assert_equal 403, status
  end

  def test_a_bare_env_is_read_too
    visitor = Mettr::Rack.new(APP, client: @mettr).visitor({"PATH_INFO" => "/a"})

    assert_equal Mettr::Visitor.new(url: "http://localhost/a", ip: nil, user_agent: nil, user_id: nil, staff: false), visitor
  end

  def test_takes_the_apps_client_by_default
    Mettr.reset!
    Mettr.configure do |config|
      # Every request sampled, so Kernel#rand (always under 1) decides nothing.
      config.options = {secret_key: "sk", enabled: true, flush_interval: 0, transport: @transport, response_time_sample: 1.0}
    end
    Mettr::Rack.new(APP).call(Rack::MockRequest.env_for("/nope"))
    Mettr.client.flush

    assert_equal ["404", "response_time"], @transport.events.map { |event| event["name"] }
  ensure
    Mettr.reset!
  end
end

class ModuleTest < Minitest::Test
  include ClientHelpers

  def teardown
    super
    Mettr.reset!
  end

  def test_sends_the_apps_own_events_with_the_request_being_served
    Mettr.configure { |config| config.options = {secret_key: "sk", enabled: true, flush_interval: 0, transport: @transport} }
    Mettr.event("outside")

    Thread.current[Mettr::Rack::ENV_KEY] = Rack::MockRequest.env_for("https://example.com/checkout", "HTTP_USER_AGENT" => "Mozilla/5.0")
    Mettr.event("signup", {plan: "pro"}, user_id: 42)
    Mettr.revenue("order", 49.5, "EUR", nil, user_id: 42)
    Mettr.revenue("tip", 1, "EUR")
    Mettr.subscription(id: "s", status: "active", amount: 19, currency: "USD")
    Mettr.client.flush

    assert_equal [
      {"type" => "event", "name" => "outside"},
      {"type" => "event", "name" => "signup", "props" => {"plan" => "pro"}, "user_id" => "42", "url" => "https://example.com/checkout", "user_agent" => "Mozilla/5.0"},
      {"type" => "revenue", "name" => "order", "revenue" => {"amount" => 49.5, "currency" => "EUR"}, "user_id" => "42", "url" => "https://example.com/checkout", "user_agent" => "Mozilla/5.0"},
      {"type" => "revenue", "name" => "tip", "revenue" => {"amount" => 1, "currency" => "EUR"}, "url" => "https://example.com/checkout", "user_agent" => "Mozilla/5.0"}
    ], @transport.events
    assert_equal 1, @transport.sent.count { |url, _, _| url.end_with?("/subscriptions") }
  ensure
    Thread.current[Mettr::Rack::ENV_KEY] = nil
  end
end
