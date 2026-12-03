# frozen_string_literal: true

require "net/http"
require "uri"

module Mettr
  # HTTP on the standard library: no dependency to clash with the app's.
  # Net::HTTP never follows a redirect (the key stays with mettr) and
  # verifies TLS by default.
  class Transport
    # POST a body; the status mettr answered, or 0 when it could not be reached.
    def post(url, body, headers, timeout)
      request(url, timeout) do |uri|
        post = Net::HTTP::Post.new(uri)
        headers.each { |name, value| post[name] = value }
        post.body = body
        post
      end.first
    end

    # GET a text; its status and body, or [0, ""] when it could not be reached.
    def get(url, timeout)
      request(url, timeout) { |uri| Net::HTTP::Get.new(uri) }
    end

    private

    def request(url, timeout)
      uri = URI.parse(url)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == "https"
      http.open_timeout = http.read_timeout = http.write_timeout = timeout
      response = http.start { |connection| connection.request(yield(uri)) }

      [response.code.to_i, response.body.to_s.dup.force_encoding(Encoding::UTF_8)]
    rescue # timeouts, refused connections, TLS failures, a malformed endpoint
      [0, ""]
    end
  end
end
