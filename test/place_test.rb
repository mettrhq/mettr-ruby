# frozen_string_literal: true

require_relative "test_helper"

class PlaceTest < Minitest::Test
  include ClientHelpers

  CLOUDFLARE = "104.16.0.1"
  KYIV = {"country" => "UA", "city" => "Kyiv"}.freeze

  def teardown
    ENV.delete("METTR_WORKER")
    super
  end

  def placed(env, relay = CLOUDFLARE)
    Mettr::Place.visitor(relay, env)
  end

  def handed(place)
    {"HTTP_METTR_PLACE" => URI.encode_uri_component(JSON.generate(place)), "HTTP_CF_IPCOUNTRY" => "DE"}
  end

  def test_the_place_in_cloudflares_headers
    assert_equal(
      {"country" => "PL", "region" => "Lesser Poland", "region_code" => "12", "city" => "Kraków", "lat" => 50.06, "lon" => 19.94, "timezone" => "Europe/Warsaw"},
      placed(
        "HTTP_CF_IPCOUNTRY" => "PL", "HTTP_CF_REGION" => "Lesser Poland", "HTTP_CF_REGION_CODE" => "12", "HTTP_CF_IPCITY" => "Kraków".b,
        "HTTP_CF_IPLATITUDE" => "50.06", "HTTP_CF_IPLONGITUDE" => "19.94", "HTTP_CF_TIMEZONE" => "Europe/Warsaw"
      )
    )
  end

  def test_leaves_out_what_mettr_would_refuse
    assert_equal(
      {"country" => "UA"},
      placed("HTTP_CF_IPCOUNTRY" => "UA", "HTTP_CF_IPCITY" => "\xC3", "HTTP_CF_IPLATITUDE" => "91", "HTTP_CF_IPLONGITUDE" => "x", "HTTP_CF_TIMEZONE" => "a b")
    )
  end

  def test_no_place_without_a_country_or_away_from_cloudflare
    assert_nil placed({})
    assert_nil placed("HTTP_CF_IPCOUNTRY" => "XX")
    assert_nil placed("HTTP_CF_IPCOUNTRY" => "T1")
    assert_nil placed({"HTTP_CF_IPCOUNTRY" => "UA"}, "203.0.113.7")
    assert_nil placed({"HTTP_CF_IPCOUNTRY" => "UA"}, nil)
  end

  def test_the_relay_may_be_the_visitors_address_already
    headers = ->(connecting) { {"HTTP_CF_IPCOUNTRY" => "UA", "HTTP_CF_CONNECTING_IP" => connecting} }

    assert_equal({"country" => "UA"}, placed(headers["203.0.113.9"], "::ffff:203.0.113.9"))
    assert_equal({"country" => "UA"}, placed(headers["2001:DB8:0::7"], "2001:db8::7"))
    assert_nil placed(headers["203.0.113.9"], "198.51.100.4")
    assert_nil placed(headers["nonsense"], "nonsense")
  end

  def test_the_workers_place_once_it_is_on
    assert_equal({"country" => "DE"}, placed(handed(KYIV)))

    ENV["METTR_WORKER"] = "true"

    assert_equal KYIV, placed(handed(KYIV))
    assert_equal({"country" => "DE"}, placed(handed("nonsense")))
    assert_equal({"country" => "DE"}, placed("HTTP_METTR_PLACE" => "%", "HTTP_CF_IPCOUNTRY" => "DE"))
    assert_equal({"country" => "DE"}, placed("HTTP_CF_IPCOUNTRY" => "DE"))
  end

  def test_an_event_carries_its_visitors_place
    mettr = client
    visitor = Mettr::Rack.new(nil, client: mettr).visitor("REMOTE_ADDR" => CLOUDFLARE, "HTTP_CF_IPCOUNTRY" => "UA")
    mettr.event("signup", nil, visitor)
    mettr.record({"type" => "event", "name" => "other", "ip" => "198.51.100.1"}, visitor)
    mettr.flush

    assert_equal [{"country" => "UA"}, nil], @transport.events.map { |event| event["place"] }
  end
end
