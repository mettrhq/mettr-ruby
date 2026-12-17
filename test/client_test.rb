# frozen_string_literal: true

require_relative "test_helper"

class ContractTest < Minitest::Test
  SHARED = JSON.parse(File.read(File.expand_path("../sdk-contract.json", __dir__)))
  C = Mettr::Contract

  def test_the_gem_sends_by_the_shared_contract
    assert_equal SHARED["endpoint"], C::DEFAULT_ENDPOINT
    assert_equal SHARED["paths"], C::PATHS.transform_keys(&:to_s)
    assert_equal SHARED["limits"], {
      "batch" => C::BATCH, "import_batch" => C::IMPORT_BATCH, "subscriptions_batch" => C::SUBSCRIPTIONS_BATCH,
      "props" => C::MAX_PROPS, "prop_length" => C::MAX_PROP_LENGTH
    }
    assert_equal SHARED["subscription"], {"statuses" => C::SUBSCRIPTION_STATUSES, "intervals" => C::SUBSCRIPTION_INTERVALS}
    assert_equal SHARED["proxy"], {
      "path" => C::PROXY_PATH, "max_bytes" => C::PROXY_MAX_BYTES, "max_events" => C::PROXY_MAX_EVENTS,
      "types" => C::PROXY_TYPES, "fields" => C::PROXY_FIELDS, "script_cache_seconds" => C::SCRIPT_CACHE_SECONDS,
      "script_retry_seconds" => C::SCRIPT_RETRY_SECONDS
    }
    assert_equal SHARED["timeout_seconds"], C::TIMEOUT_SECONDS
    assert_equal SHARED["response_time_sample"], C::RESPONSE_TIME_SAMPLE
    assert_equal SHARED["crawler_pattern"], C::CRAWLER_PATTERN.source
    assert_equal SHARED["cloudflare"], C::CLOUDFLARE
    assert_equal SHARED["mcp"].except("about"), {
      "methods" => C::MCP_METHODS, "props" => C::MCP_PROPS, "outcomes" => C::MCP_OUTCOMES,
      "error_length" => C::MCP_ERROR_LENGTH, "meta" => C::MCP_META.transform_keys(&:to_s),
      "session_header" => C::MCP_SESSION_HEADER
    }
  end
end

class IPTest < Minitest::Test
  def test_cf_connecting_ip_counts_only_from_cloudflare
    assert_equal "198.51.100.9", Mettr::IP.visitor("104.16.0.1", "198.51.100.9")
    assert_equal "2001:db8::9", Mettr::IP.visitor("2a06:98c0::1", " 2001:db8::9 ")
    assert_equal "203.0.113.7", Mettr::IP.visitor("203.0.113.7", "198.51.100.9")
  end

  def test_the_relay_otherwise
    assert_equal "104.16.0.1", Mettr::IP.visitor("104.16.0.1", nil)
    assert_equal "104.16.0.1", Mettr::IP.visitor("104.16.0.1", "evil")
    assert_nil Mettr::IP.visitor(nil, "198.51.100.9")
    assert_nil Mettr::IP.visitor("", nil)
    assert_equal "not-an-address", Mettr::IP.visitor("not-an-address", nil)
    assert_equal "127.0.0.1", Mettr::IP.visitor("::ffff:127.0.0.1", nil)
    assert_equal "198.51.100.9", Mettr::IP.visitor("::ffff:104.16.0.1", "::ffff:198.51.100.9")
    assert_equal "fe80::1", Mettr::IP.visitor("fe80::1%en0", nil)
  end

  def test_x_forwarded_for_gives_its_first_address
    assert_equal "198.51.100.9", Mettr::IP.forwarded_for("198.51.100.9, 10.0.0.1")
    assert_nil Mettr::IP.forwarded_for("unknown")
    assert_nil Mettr::IP.forwarded_for(nil)
  end
end

class ClientTest < Minitest::Test
  include ClientHelpers

  VISITOR = Mettr::Visitor.new(url: "https://example.com/pricing?plan=pro", ip: "203.0.113.7", user_agent: "Mozilla/5.0", user_id: "42")
  SEEN = {"url" => VISITOR.url, "ip" => "203.0.113.7", "user_agent" => "Mozilla/5.0", "user_id" => "42"}.freeze

  def test_settings_come_from_the_environment
    ENV["METTR_SECRET_KEY"] = "sk_env"
    ENV["METTR_PUBLIC_KEY"] = "pk_env"
    ENV["METTR_ENDPOINT"] = "https://mettr.example/"
    ENV["METTR_PROXY_PATH"] = "/stats/"
    mettr = Mettr::Client.new

    assert_equal ["sk_env", "pk_env", "https://mettr.example", "stats", true],
      [mettr.secret_key, mettr.public_key, mettr.endpoint, mettr.proxy_path, mettr.enabled]
  end

  def test_mettr_is_on_once_a_key_is_set_unless_told
    refute Mettr::Client.new.enabled
    assert Mettr::Client.new(public_key: "pk").enabled

    ENV["METTR_ENABLED"] = "off"
    refute Mettr::Client.new(secret_key: "sk").enabled

    ENV["METTR_ENABLED"] = "true"
    assert Mettr::Client.new.enabled
    refute Mettr::Client.new(enabled: false).enabled

    ENV["METTR_ENABLED"] = ""
    refute Mettr::Client.new.enabled
  end

  def test_the_proxy_path
    assert_equal "_live", Mettr::Client.new.proxy_path
    assert_nil Mettr::Client.new(proxy_path: nil).proxy_path
    assert_nil Mettr::Client.new(proxy_path: "/").proxy_path
  end

  def test_events_carry_what_the_request_knows_of_the_visitor
    mettr = client
    mettr.event("signup", {plan: "pro"}, VISITOR)
    mettr.error("PaymentFailed", nil, VISITOR)
    mettr.revenue("order", 49.5, "EUR", {items: 2}, VISITOR)
    mettr.event("export")
    assert mettr.flush

    url, _, headers = @transport.sent.first
    assert_equal "https://mettr.app/api/v1/events", url
    assert_equal({"Authorization" => "Bearer sk_test", "Content-Type" => "application/json", "Accept" => "application/json",
                  "User-Agent" => "mettr-ruby/#{Mettr::VERSION}"}, headers)
    assert_equal [
      {"type" => "event", "name" => "signup", "props" => {"plan" => "pro"}, **SEEN},
      {"type" => "error", "name" => "PaymentFailed", **SEEN},
      {"type" => "revenue", "name" => "order", "revenue" => {"amount" => 49.5, "currency" => "EUR"}, "props" => {"items" => 2}, **SEEN},
      {"type" => "event", "name" => "export"}
    ], @transport.events
  end

  def test_an_event_keeps_an_address_of_its_own_even_none
    mettr = client
    mettr.record({"type" => "presence", "url" => nil}, VISITOR)
    mettr.record({type: "event", name: "b", user_id: "7", ip: "198.51.100.1", user_agent: "X", props: {}}, VISITOR)
    mettr.flush

    assert_equal [
      {"type" => "presence", "ip" => "203.0.113.7", "user_agent" => "Mozilla/5.0", "user_id" => "42"},
      {"type" => "event", "name" => "b", "url" => VISITOR.url, "ip" => "198.51.100.1", "user_agent" => "X", "user_id" => "7"}
    ], @transport.events
  end

  def test_a_crawl_is_nobodys
    mettr = client
    mettr.crawl(200, Mettr::Visitor.new(url: "https://example.com/", user_agent: "GPTBot", user_id: "42"))
    mettr.flush

    assert_equal [{"type" => "crawl", "props" => {"status" => 200}, "url" => "https://example.com/", "user_agent" => "GPTBot"}], @transport.events
  end

  def test_nothing_while_off_for_staff_or_on_an_ignored_path
    off = client(enabled: false)
    off.event("a")
    off.subscription(id: "s", status: "active", amount: 1, currency: "USD")
    off.flush
    assert_empty @transport.sent

    mettr = client(ignore: ["up", "/health/*"])
    mettr.event("staff", nil, Mettr::Visitor.new(staff: true))
    mettr.event("up", nil, Mettr::Visitor.new(url: "https://example.com/up?x=1"))
    mettr.event("health", nil, Mettr::Visitor.new(url: "/health/db/primary"))
    mettr.event("kept", nil, Mettr::Visitor.new(url: "/upgrade"))
    mettr.event("root", nil, Mettr::Visitor.new(url: "https://example.com"))
    mettr.event("odd", nil, Mettr::Visitor.new(url: "/a b"))
    mettr.flush

    assert_equal %w[kept root odd], @transport.events.map { |event| event["name"] }
  end

  NotFound = Class.new(StandardError) { def status = 404 }
  Unavailable = Class.new(StandardError) { def status_code = 503 }

  def test_an_exception_goes_by_its_class_never_a_clients
    mettr = client
    mettr.exception(ArgumentError.new("card 4242"))
    mettr.exception(NotFound.new)
    mettr.exception(Unavailable.new)
    mettr.flush
    assert_equal [{"class" => "ArgumentError"}, {"class" => "ClientTest::Unavailable"}], @transport.events.map { |event| event["props"] }

    quiet = client(track: {exceptions: false})
    quiet.exception(RuntimeError.new)
    assert quiet.flush
  end

  def test_goes_in_batches_of_100_and_flushes_a_full_one
    assert client.send_events(Array.new(250) { |n| {"type" => "event", "name" => "e#{n}"} })
    assert_equal [100, 100, 50], @transport.sent.map { |_, body, _| body["events"].size }

    @transport.sent.clear
    mettr = client
    100.times { mettr.event("e") }
    assert_equal 1, @transport.sent.size
  end

  def test_waits_the_flush_interval_in_the_background
    mettr = client(flush_interval: 0.05)
    mettr.event("a")
    mettr.event("b")
    assert_empty @transport.sent

    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2
    sleep 0.01 while @transport.sent.empty? && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline

    assert_equal %w[a b], @transport.events.map { |event| event["name"] }
  end

  def test_answers_false_and_tells_on_error_without_the_events
    errors = []
    @transport.status = 422
    refute client(on_error: errors.method(:<<)).send_events([{"type" => "event", "name" => "secret-thing"}])
    @transport.status = 0
    refute client(on_error: errors.method(:<<)).send_events([{"type" => "event", "name" => "x"}])
    @transport.status = 500
    refute client.send_events([{"type" => "event", "name" => "x"}])

    assert_equal ["mettr answered 422 on /api/v1/events", "mettr could not be reached on /api/v1/events"], errors
  end

  def test_nothing_without_a_secret_key_or_anything_to_send
    refute client(secret_key: "").send_events([{"type" => "event", "name" => "x"}])
    refute client.send_events([])
    assert client.flush
    assert_empty @transport.sent
  end

  def test_subscriptions_as_the_api_takes_them
    mettr = client
    mettr.subscription(
      id: "sub_1", status: "active", amount: 19, currency: "USD", user_id: "42", plan: "Pro",
      started_at: Time.new(2026, 1, 2, 5, 4, 5, "+02:00"), canceled_at: Time.utc(2026, 12, 1), changed_at: Time.utc(2026, 12, 1)
    )
    mettr.subscription(id: "sub_2", status: "trialing", amount: 190, currency: "USD", interval: "year", interval_count: 2)
    mettr.flush

    url, body, = @transport.sent.first
    assert_equal "https://mettr.app/api/v1/subscriptions", url
    assert_equal({"subscriptions" => [
      {"id" => "sub_1", "status" => "active", "amount" => 19, "currency" => "USD", "interval" => "month", "interval_count" => 1,
       "user_id" => "42", "plan" => "Pro", "started_at" => "2026-01-02T03:04:05Z", "canceled_at" => "2026-12-01T00:00:00Z",
       "changed_at" => "2026-12-01T00:00:00Z"},
      {"id" => "sub_2", "status" => "trialing", "amount" => 190, "currency" => "USD", "interval" => "year", "interval_count" => 2}
    ]}, body)
  end

  def test_history_and_annotations
    mettr = client
    rows = Array.new(1500) { |n| {"type" => "pageview", "url" => "https://example.com/", "ts" => "2025-01-01T00:00:00Z", "source_id" => n.to_s} }

    assert mettr.import(rows)
    assert mettr.annotation("Deployed v2", url: "https://example.com/v2", ts: Time.utc(2026, 12, 3, 10))
    assert mettr.annotation("Hotfix")
    assert_equal [
      ["https://mettr.app/api/v1/import", 1000],
      ["https://mettr.app/api/v1/import", 500],
      ["https://mettr.app/api/v1/annotations", {"title" => "Deployed v2", "url" => "https://example.com/v2", "ts" => "2026-12-03T10:00:00Z"}],
      ["https://mettr.app/api/v1/annotations", {"title" => "Hotfix"}]
    ], @transport.sent.map { |url, body, _| [url, body["events"]&.size || body] }
  end

  def test_a_finished_request
    mettr = client(random: -> { 0.01 })
    mettr.finished(status: 404, ms: 3, route: nil, visitor: Mettr::Visitor.new(url: "https://example.com/x", user_agent: "Googlebot/2.1"))
    mettr.finished(status: 404, ms: 12.6, route: "/posts/:id", visitor: VISITOR)
    mettr.finished(status: 404, ms: 1, route: nil, visitor: Mettr::Visitor.new(url: "https://example.com/_live/nope"))
    mettr.flush

    assert_equal [
      ["crawl", nil, {"status" => 404}],
      ["event", "response_time", {"ms" => 3, "route" => "(none)", "status" => 404}],
      ["error", "404", nil],
      ["event", "response_time", {"ms" => 13, "route" => "/posts/:id", "status" => 404}]
    ], @transport.events.map { |event| [event["type"], event["name"], event["props"]] }
    refute mettr.crawler?(nil)
    refute mettr.proxy?(nil)
    refute client(proxy_path: nil).proxy?("/_live/events")
    refute mettr.ignores?(nil)
  end

  def test_a_feed_reader_is_a_crawler_and_a_cubot_phone_a_person
    mettr = client
    cubot = "Mozilla/5.0 (Linux; Android 13; CUBOT KINGKONG 9) AppleWebKit/537.36 Chrome/120.0 Mobile Safari/537.36"

    assert mettr.crawler?("Feedly/1.0 (+http://www.feedly.com/fetcher.html; 3 subscribers)")
    assert mettr.crawler?("Mozilla/5.0 (compatible; Amzn-User/0.1)")
    refute mettr.crawler?(cubot)
    # Asked again, the answer comes from what was kept.
    refute mettr.crawler?(cubot)
  end

  def test_the_answers_kept_start_again_once_full
    mettr = client

    Mettr::Contract::CRAWLER_ANSWERS.times { |i| mettr.crawler?("Agent #{i}") }
    assert mettr.crawler?("Googlebot/2.1")
    assert_equal 1, mettr.instance_variable_get(:@answers).size
  end

  def test_an_error_goes_with_the_page_the_visitor_came_from
    mettr = client(response_time_sample: 0)
    came = VISITOR.dup.tap { |visitor| visitor.referrer = "https://example.com/docs" }

    mettr.finished(status: 404, ms: 3, route: nil, visitor: came)
    mettr.error("PaymentFailed", nil, came)
    # One the event names wins, even on another kind of event.
    mettr.record({type: "pageview", referrer: "https://www.google.com/"}, came)
    mettr.event("signup", nil, came)
    # Empty, or longer than mettr takes: left out.
    mettr.error("404", nil, VISITOR.dup.tap { |visitor| visitor.referrer = "" })
    mettr.error("404", nil, VISITOR.dup.tap { |visitor| visitor.referrer = "https://example.com/" + "a" * Mettr::MAX_REFERRER })
    mettr.flush

    assert_equal [
      "https://example.com/docs",
      "https://example.com/docs",
      "https://www.google.com/",
      nil,
      nil,
      nil
    ], @transport.events.map { |event| event["referrer"] }
  end

  def test_neither_404s_nor_crawls_nor_timings_when_told_not_to
    mettr = client(track: {not_found: false, crawlers: false}, response_time_sample: 0)
    mettr.finished(status: 404, ms: 3, route: nil, visitor: VISITOR)
    mettr.finished(status: 200, ms: 3, route: nil, visitor: Mettr::Visitor.new(user_agent: "GPTBot"))
    mettr.flush

    assert_empty @transport.sent
  end

  def test_the_script_tag
    assert_equal '<script defer data-key="pk_test" data-api="/_live/events" src="/_live/script.js"></script>', client.script_tag
    assert_equal '<script defer data-key="pk_&quot;x&quot;" src="https://mettr.app/script.js"></script>',
      client(proxy_path: nil, public_key: 'pk_"x"').script_tag
    assert_equal "", client(enabled: false).script_tag
    assert_equal "", client(public_key: "").script_tag
  end

  def test_the_proxy_serves_the_script_kept_for_an_hour
    mettr = client
    status, headers, body = mettr.proxy_script
    assert_equal [200, "/* s */"], [status, body]
    assert_equal({"content-type" => "application/javascript; charset=utf-8", "cache-control" => "public, max-age=3600"}, headers)
    mettr.proxy_script
    assert_equal 1, @transport.gets

    mettr.instance_variable_get(:@script)[1] = 0
    mettr.proxy_script
    assert_equal 2, @transport.gets

    @transport.script = [0, ""]
    _, headers, body = client.proxy_script
    assert_equal ["/* mettr is unavailable */", "public, max-age=60"], [body, headers["cache-control"]]
  end

  def test_the_proxy_passes_on_only_what_a_browser_may_send
    mettr = client
    body = {
      "key" => "pk_test",
      "events" => [
        {"type" => "pageview", "url" => "https://example.com/a", "referrer" => "https://google.com/", "user_id" => "forged", "ts" => "2020-01-01"},
        {"type" => "revenue", "name" => "fake", "revenue" => {"amount" => 1000, "currency" => "USD"}},
        {"type" => "error", "name" => "js_error", "url" => "https://example.com/a", "props" => {"message" => "x is not defined", "class" => "ReferenceError", "line" => 3}},
        {"type" => "vital", "url" => "https://example.com/a", "props" => {"lcp" => 1200}},
        {"type" => "presence", "url" => 42},
        "nonsense"
      ]
    }

    assert_equal [202, {"accepted" => 4}], mettr.proxy_events(JSON.generate(body), VISITOR)
    mettr.flush
    seen = {"ip" => "203.0.113.7", "user_agent" => "Mozilla/5.0", "user_id" => "42"}
    assert_equal [
      {"type" => "pageview", "url" => "https://example.com/a", "referrer" => "https://google.com/", **seen},
      {"type" => "error", "name" => "js_error", "url" => "https://example.com/a", "props" => {"message" => "x is not defined", "class" => "ReferenceError", "line" => 3}, **seen},
      {"type" => "vital", "url" => "https://example.com/a", "props" => {"lcp" => 1200}, **seen},
      {"type" => "presence", **seen}
    ], @transport.events
  end

  def test_the_proxy_takes_one_event_at_most_20_and_refuses_the_rest
    mettr = client
    assert_equal [202, {"accepted" => 1}], mettr.proxy_events('{"key":"pk_test","type":"event","name":"x"}', Mettr::Visitor.new)
    assert_equal [202, {"accepted" => 20}], mettr.proxy_events(JSON.generate("key" => "pk_test", "events" => [{"type" => "event", "name" => "x"}] * 30), Mettr::Visitor.new)
    assert_equal 403, mettr.proxy_events('{"key":"pk_other"}', Mettr::Visitor.new).first
    assert_equal 403, mettr.proxy_events("{nope", Mettr::Visitor.new).first
    assert_equal 403, mettr.proxy_events('"pk_test"', Mettr::Visitor.new).first
    assert_equal 403, client(public_key: "").proxy_events('{"key":""}', Mettr::Visitor.new).first
    assert_equal [413, {"message" => "The body is too large."}], mettr.proxy_events("a" * 70_000, Mettr::Visitor.new)
  end
end
