# frozen_string_literal: true

require "json"
require "uri"

module Mettr
  # Where Cloudflare says the visitor is, on a request it relayed.
  module Place
    # The place's fields and Cloudflare's header for each, as Rack names it.
    HEADERS = {
      "country" => "HTTP_CF_IPCOUNTRY",
      "region" => "HTTP_CF_REGION",
      "region_code" => "HTTP_CF_REGION_CODE",
      "city" => "HTTP_CF_IPCITY",
      "lat" => "HTTP_CF_IPLATITUDE",
      "lon" => "HTTP_CF_IPLONGITUDE",
      "timezone" => "HTTP_CF_TIMEZONE"
    }.freeze

    WORKER = "HTTP_#{Contract::PLACE_HEADER.upcase.tr("-", "_")}".freeze

    module_function

    # The place, or nil when Cloudflare says nothing (or did not relay the
    # request) and mettr goes by the address. With METTR_WORKER=true a
    # Cloudflare Worker in front of the app hands it on in Mettr-Place
    # (withPlace of @mettr/cloudflare); otherwise it is in Cloudflare's own
    # headers: the country, and the rest when the zone adds visitor location
    # headers.
    def visitor(relay, env)
      return nil unless IP.placed_by_cloudflare?(relay, env["HTTP_CF_CONNECTING_IP"])

      worker = %w[1 true yes on].include?(ENV["METTR_WORKER"].to_s.downcase)
      (from_worker(env[WORKER]) if worker) || known(HEADERS.transform_values { |name| env[name] })
    end

    def from_worker(header)
      said = JSON.parse(URI.decode_uri_component(header.to_s))
      said.is_a?(Hash) ? known(said) : nil
    rescue JSON::ParserError, ArgumentError
      nil
    end

    # What is known of the place, in the shape mettr takes: it refuses a
    # batch with a field it cannot read, so anything odd is left out. "XX"
    # is a country Cloudflare does not know, "T1" is Tor.
    def known(said)
      country = text(said["country"], 2)
      return nil if country.nil? || country == "XX" || !country.match?(/\A[A-Z]{2}\z/)

      timezone = text(said["timezone"], 64)
      {
        "country" => country,
        "region" => text(said["region"], 100),
        "region_code" => text(said["region_code"], 10),
        "city" => text(said["city"], 100),
        "lat" => degrees(said["lat"], 90),
        "lon" => degrees(said["lon"], 180),
        "timezone" => (timezone if timezone&.match?(%r{\A[A-Za-z0-9_+\-/]+\z}))
      }.compact
    end

    # Rack gives a header as bytes; Cloudflare writes UTF-8.
    def text(value, length)
      return nil unless value.is_a?(String) && !value.empty?

      utf8 = value.dup.force_encoding(Encoding::UTF_8)
      utf8.valid_encoding? ? utf8[0, length] : nil
    end

    def degrees(value, most)
      number = Float(value, exception: false)
      (number && number.abs <= most) ? number : nil
    end
  end
end
