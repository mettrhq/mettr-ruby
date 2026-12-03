# frozen_string_literal: true

require "digest"
require "json"
require "stringio"

module Mettr
  # Calls to your own MCP server, for mettr's MCP panels. Rack middleware for
  # the server's path, outside its auth, so the 401 that sends a client to
  # sign in is counted too:
  #
  #   use Mettr::Mcp, path: "/mcp", user: ->(env) { env["warden"]&.user&.id }
  #
  # Each call an AI assistant makes (the handshake, a tool, a resource, a
  # prompt) is sent as an mcp.* event with the client, how the call ended and
  # how long it took. What a call was about is sent (the tool's, resource's
  # or prompt's name), never what it carried or what came back; a failed
  # call's message only with errors: true (it may quote the user). Nothing of
  # the client's address or user agent is sent: they are the assistant's
  # servers', not the person's. Lists and pings are not sent. Mettr::Rack
  # sends no crawl, 404 or timing for the path.
  class Mcp
    ENV_KEY = "mettr.mcp"

    TARGETS = {"mcp.tool" => "tool", "mcp.resource" => "resource", "mcp.prompt" => "prompt"}.freeze

    # How many older clients' sessions are remembered at once.
    SESSIONS = 10_000

    # How much of an answer is read for its outcome; the rest still goes to the client.
    MAX_ANSWER = 1_048_576

    # path: the MCP server's path (a String, a Regexp, or nil for every
    # request that reaches the middleware); user: the signed-in user's id
    # from the Rack env, read once the server has answered (Mettr.configure's,
    # else Warden's); staff: whether the request is staff's; errors: send a
    # failed call's message.
    def initialize(app, client: nil, path: "/mcp", user: nil, staff: nil, errors: false)
      @app = app
      @client = client
      @path = path
      @user = user
      @staff = staff
      @errors = errors
      @clients = {}
      @mutex = Mutex.new
    end

    def call(env)
      return @app.call(env) unless mcp?(env)

      env[ENV_KEY] = true
      return @app.call(env) unless env["REQUEST_METHOD"] == "POST"

      raw = env["rack.input"]&.read.to_s
      env["rack.input"] = StringIO.new(raw)
      calls = messages(raw).select do |message|
        message.is_a?(Hash) && !message["id"].nil? && Contract::MCP_METHODS.key?(message["method"])
      end
      return @app.call(env) if calls.empty?

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      begin
        status, headers, body = @app.call(env)
      rescue Exception # rubocop:disable Lint/RescueException -- counted, then raised again
        record(env, calls, 500, {}, "", started)
        raise
      end

      done = ->(answer) { record(env, calls, status.to_i, headers, answer, started) }

      # A streaming body (Rack 3's call) is not read: the call goes without its outcome.
      unless body.respond_to?(:each)
        done.call("")
        return [status, headers, body]
      end

      [status, headers, Answer.new(body, done)]
    end

    # The answer as it goes to the client, kept up to MAX_ANSWER; the calls
    # are sent once it is closed.
    class Answer
      def initialize(body, done)
        @body = body
        @done = done
        @kept = +""
      end

      def each
        @body.each do |chunk|
          @kept << chunk.to_s.b if @kept.bytesize < MAX_ANSWER
          yield chunk
        end
      end

      def close
        @body.close if @body.respond_to?(:close)
      ensure
        done = @done
        @done = nil
        done&.call(@kept)
      end
    end

    private

    def mcp?(env)
      return true if @path.nil?

      path = "#{env["SCRIPT_NAME"]}#{env["PATH_INFO"]}"
      @path.is_a?(Regexp) ? @path.match?(path) : path.chomp("/") == @path.chomp("/")
    end

    def record(env, calls, status, headers, answer, started)
      ms = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000
      out = headers.to_h { |name, value| [name.to_s.downcase, Array(value).first.to_s] }
      answers = answers(answer, out.fetch("content-type", ""))
      session = [env["HTTP_MCP_SESSION_ID"], out["mcp-session-id"]].find { |value| !value.to_s.empty? }
      hashed = session && Digest::SHA256.hexdigest(session)
      visitor = Visitor.new(user_id: user(env)&.to_s, staff: staff(env))
      client = @client || Mettr.client

      calls.each do |call|
        client.record(event(call, env, status, answers, ms, hashed), visitor)
      end
    rescue
      # Counting never stands in the call's way.
      nil
    end

    def event(call, env, status, answers, ms, hashed)
      method = call["method"]
      name = Contract::MCP_METHODS[method]
      params = object(call["params"])
      meta = object(params["_meta"])
      said, version = client_of(method, params, meta, hashed, env["HTTP_USER_AGENT"].to_s)
      target = TARGETS[name]
      what = text((method == "resources/read") ? params["uri"] : params["name"], 200)
      what = what.sub(/[?#].*\z/m, "") if what && method == "resources/read"
      protocol = meta[Contract::MCP_META[:protocol_version]] ||
        ((method == "initialize") ? params["protocolVersion"] : nil) || env["HTTP_MCP_PROTOCOL_VERSION"]

      props = {
        **((target && what && !what.empty?) ? {target => what} : {}),
        "client" => said,
        "client_version" => version,
        "protocol" => text(protocol, 20),
        **outcome(status, answers[key(call["id"])]),
        "duration_ms" => ms.round,
        # Names the visitor when no user is signed in; never the session itself.
        "session" => hashed
      }.compact

      {"type" => "event", "name" => name, "url" => nil, "props" => props}
    end

    # How the call ended: refused at the door (sign_in, forbidden, throttled,
    # failed, with the status), a JSON-RPC error, the tool's own error, or ok.
    def outcome(status, answer)
      failed = (status >= 400) ? {"status" => status} : {}
      error = answer&.fetch("error", nil)

      if error.is_a?(Hash)
        code = error["code"]
        return {"outcome" => "error", **failed, "error_code" => code.is_a?(Integer) ? code : nil, "error" => message(error["message"])}
      end

      if status >= 400
        named = {401 => "sign_in", 403 => "forbidden", 429 => "throttled"}
        return {"outcome" => named.fetch(status, "failed"), **failed}
      end

      return {} if answer.nil?

      result = object(answer["result"])
      return {"outcome" => "ok"} unless result["isError"] == true

      content = result["content"]
      first = object(content.is_a?(Array) ? content.first : nil)

      {"outcome" => "tool_error", "error" => message(first["text"])}
    end

    def message(value)
      return nil unless @errors && value.is_a?(String)

      kept = value.strip[0, Contract::MCP_ERROR_LENGTH]
      kept.empty? ? nil : kept
    end

    # The client by what it said of itself: in each request since MCP
    # 2026-07-28, in its initialize before (remembered for its session), else
    # the first word of its user agent ("Claude-User", "Cursor").
    def client_of(method, params, meta, session, user_agent)
      info = object(meta[Contract::MCP_META[:client_info]] || ((method == "initialize") ? params["clientInfo"] : nil))
      name = text(info["name"], 100)

      unless name.nil?
        said = [name, text(info["version"], 50)]
        remember(session, said) unless session.nil?
        return said
      end

      known = session && @mutex.synchronize { @clients[session] }
      return known unless known.nil?

      [user_agent[%r{\A[^\s/;(]+}]&.slice(0, 100), nil]
    end

    def remember(session, said)
      @mutex.synchronize do
        @clients.delete(session)
        @clients[session] = said
        @clients.shift while @clients.size > SESSIONS
      end
    end

    # The JSON-RPC answers by the id they answer, from JSON or a stream of events.
    def answers(raw, content_type)
      found = if content_type.start_with?("text/event-stream")
        lines = String.new(raw, encoding: Encoding::UTF_8).scrub.each_line
        lines.select { |line| line.start_with?("data:") }.flat_map { |line| messages(line[5..].strip) }
      else
        messages(raw)
      end

      found.select { |answer| answer.is_a?(Hash) && answer.key?("id") }.to_h { |answer| [key(answer["id"]), answer] }
    end

    def messages(raw)
      body = JSON.parse(raw)
      body.is_a?(Array) ? body : [body]
    rescue JSON::ParserError, EncodingError
      []
    end

    def user(env)
      reader = @user || Mettr.configuration.user
      return reader.call(env) unless reader.nil?

      user = env["warden"]&.user
      user.respond_to?(:id) ? user.id : nil
    end

    def staff(env)
      reader = @staff || Mettr.configuration.staff
      reader ? reader.call(env) : false
    end

    def object(value)
      value.is_a?(Hash) ? value : {}
    end

    def text(value, length)
      (value.is_a?(String) && !value.empty?) ? value[0, length] : nil
    end

    def key(id)
      JSON.generate(id)
    end
  end
end
