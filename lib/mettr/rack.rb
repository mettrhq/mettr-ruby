# frozen_string_literal: true

module Mettr
  # Rack middleware (Rails, Sinatra, Roda, Hanami): serves the first-party
  # proxy (/_live/script.js, /_live/events), and once a response is ready
  # sends a crawler's visit as a crawl, a 404 as an error, an exception by
  # its class and a sample of response times.
  #
  #   use Mettr::Rack, user: ->(env) { env["warden"]&.user&.id }
  class Rack
    ENV_KEY = "mettr.visitor"

    # user: the signed-in user's id from the Rack env (Warden's by default);
    # staff: whether the request is staff's; trust_forwarded: take
    # X-Forwarded-For's first address (an app behind its own proxy, when
    # Rack's REMOTE_ADDR is the proxy's).
    def initialize(app, client: nil, user: nil, staff: nil, trust_forwarded: false)
      @app = app
      @client = client
      @user = user || ->(env) { warden_user_id(env) }
      @staff = staff
      @trust_forwarded = trust_forwarded
    end

    def call(env)
      client = @client || Mettr.client
      proxied = proxy(client, env)
      return proxied unless proxied.nil?

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      Thread.current[ENV_KEY] = env

      begin
        status, headers, body = @app.call(env)
      rescue Exception => error # rubocop:disable Lint/RescueException -- reported, then raised again
        client.exception(error, visitor(env))
        finish(client, env, 500, started)
        raise
      ensure
        Thread.current[ENV_KEY] = nil
      end

      finish(client, env, status, started)
      [status, headers, body]
    end

    # The visitor as a Rack env shows them, for the app's own events.
    def visitor(env)
      relay = (Mettr::IP.forwarded_for(env["HTTP_X_FORWARDED_FOR"]) if @trust_forwarded) || env["REMOTE_ADDR"]
      user_id = @user.call(env)

      Visitor.new(
        url: url(env),
        ip: Mettr::IP.visitor(relay, env["HTTP_CF_CONNECTING_IP"]),
        user_agent: env["HTTP_USER_AGENT"],
        user_id: user_id&.to_s,
        staff: @staff ? @staff.call(env) : false,
        referrer: env["HTTP_REFERER"],
        place: Mettr::Place.visitor(relay, env)
      )
    end

    private

    def proxy(client, env)
      return nil if client.proxy_path.nil?

      path = env["PATH_INFO"]
      method = env["REQUEST_METHOD"]

      if method == "GET" && path == "/#{client.proxy_path}/script.js"
        status, headers, body = client.proxy_script
        return [status, headers, [body]]
      end

      return nil unless method == "POST" && path == "/#{client.proxy_path}/events"

      # No further than one byte past the cap.
      raw = env["rack.input"]&.read(Contract::PROXY_MAX_BYTES + 1).to_s
      status, body = client.proxy_events(raw, visitor(env))

      [status, {"content-type" => "application/json"}, [JSON.generate(body)]]
    end

    def finish(client, env, status, started)
      # An MCP server's requests are its clients' calls (Mettr::Mcp), not page visits.
      return if env[Mettr::Mcp::ENV_KEY]

      client.finished(
        status: status.to_i,
        ms: (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000,
        route: env["mettr.route"],
        visitor: visitor(env)
      )
    end

    def url(env)
      scheme = env["HTTP_X_FORWARDED_PROTO"]&.split(",")&.first&.strip || env["rack.url_scheme"] || "http"
      host = env["HTTP_X_FORWARDED_HOST"] || env["HTTP_HOST"] || env["SERVER_NAME"] || "localhost"
      query = env["QUERY_STRING"].to_s.empty? ? "" : "?#{env["QUERY_STRING"]}"

      "#{scheme}://#{host}#{env["SCRIPT_NAME"]}#{env["PATH_INFO"]}#{query}"
    end

    def warden_user_id(env)
      user = env["warden"]&.user
      user.respond_to?(:id) ? user.id : nil
    end
  end
end
