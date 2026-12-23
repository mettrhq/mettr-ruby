# frozen_string_literal: true

require "cgi/escape"
require "json"
require "time"

module Mettr
  # What the current request knows of the visitor. mettr uses the address for
  # the place and the visitor hash, and keeps nothing of it. Staff (the
  # site's own people) send nothing. The referrer (the Referer header, the
  # page they came from) goes with errors alone, so mettr tells a broken
  # link on the site from a scanner's guess, which comes with none. The place
  # is where they are, when known better than by the address (Mettr::Place).
  Visitor = Struct.new(:url, :ip, :user_agent, :user_id, :staff, :referrer, :place)

  # The longest referrer mettr takes: a longer one is left out.
  MAX_REFERRER = 8000

  # mettr's client: collects events and sends them in batches from a
  # background thread, so a request never waits on mettr. Sending never
  # raises into the app: a failed batch answers false and is told to
  # on_error, without its events.
  class Client
    attr_reader :secret_key, :public_key, :endpoint, :enabled, :proxy_path, :timeout, :flush_interval,
      :response_time_sample, :crawler_pattern, :ignore, :track

    UNSET = Object.new.freeze

    # Settings come from the environment (METTR_SECRET_KEY, METTR_PUBLIC_KEY,
    # METTR_ENDPOINT, METTR_ENABLED, METTR_PROXY_PATH); arguments win. mettr
    # is on when METTR_ENABLED says so, or else once a key is set.
    #
    # flush_interval: seconds events wait to go together; 0 sends only on
    # flush, what a serverless function or a script calls before it ends.
    def initialize(
      secret_key: nil, public_key: nil, endpoint: nil, enabled: nil, proxy_path: UNSET,
      timeout: Contract::TIMEOUT_SECONDS, flush_interval: 1.0,
      response_time_sample: Contract::RESPONSE_TIME_SAMPLE, crawler_pattern: Contract::CRAWLER_PATTERN,
      ignore: ["/up"], track: {}, transport: nil, on_error: nil, random: -> { rand }
    )
      env = ENV
      proxy = proxy_path.equal?(UNSET) ? env.fetch("METTR_PROXY_PATH", Contract::PROXY_PATH) : proxy_path
      told = enabled.nil? ? flag(env["METTR_ENABLED"]) : enabled

      @secret_key = secret_key || env["METTR_SECRET_KEY"]
      @public_key = public_key || env["METTR_PUBLIC_KEY"]
      @endpoint = (endpoint || env["METTR_ENDPOINT"] || Contract::DEFAULT_ENDPOINT).sub(%r{/+\z}, "")
      @enabled = told.nil? ? present?(@secret_key) || present?(@public_key) : told
      trimmed = proxy.to_s.gsub(%r{\A/+|/+\z}, "")
      @proxy_path = trimmed.empty? ? nil : trimmed
      @timeout = timeout
      @flush_interval = flush_interval
      @response_time_sample = response_time_sample
      @crawler_pattern = crawler_pattern
      @ignore = ignore
      @track = {not_found: true, exceptions: true, crawlers: true}.merge(track)
      @transport = transport || Transport.new
      @on_error = on_error
      @random = random
      @mutex = Mutex.new
      @answers = {}
      @answers_mutex = Mutex.new
      @events = []
      @subscriptions = []
      @thread = nil
      @script = nil
      at_exit { flush }
    end

    # A custom event: client.event("signup", {plan: "pro"}, Visitor.new(user_id: "42")).
    def event(name, props = nil, visitor = nil)
      record({"type" => "event", "name" => name, "props" => props}, visitor)
    end

    # An error: a 404, an exception, anything that broke.
    def error(name, props = nil, visitor = nil)
      record({"type" => "error", "name" => name, "props" => props}, visitor)
    end

    # An exception as an error event: its class only, never the message (it
    # may hold what the app's users typed). A client's error (a status under
    # 500: not found, a bad request) is the request's fault, not the app's.
    def exception(error, visitor = nil)
      status = [:status, :status_code, :http_status].map { |name| error.respond_to?(name) ? error.public_send(name) : nil }.compact.first
      return if !@track[:exceptions] || (status.is_a?(Integer) && status < 500)

      error("exception", {"class" => error.class.name}, visitor)
    end

    # A payment: an amount in the currency's main unit, negative for a refund.
    def revenue(name, amount, currency, props = nil, visitor = nil)
      record(
        {"type" => "revenue", "name" => name, "revenue" => {"amount" => amount, "currency" => currency}, "props" => props},
        visitor
      )
    end

    # A crawler's request: the page and its status. mettr names the crawler.
    def crawl(status, visitor)
      record({"type" => "crawl", "props" => {"status" => status}}, visitor)
    end

    # Adds an event with what the request knows of the visitor. Nothing is
    # added while mettr is off, for staff, or on a path mettr ignores.
    def record(event, visitor = nil)
      visitor ||= Visitor.new
      event = event.transform_keys(&:to_s)
      return if !@enabled || visitor.staff || ignores?(visitor.url)

      props = event["props"]
      kept = event.merge(
        # An event that says its own address keeps it, even none.
        "url" => event.key?("url") ? event["url"] : visitor.url,
        "ip" => event["ip"] || visitor.ip,
        # The visitor's, so never beside an address the event names itself.
        "place" => event["place"] || (event["ip"] ? nil : visitor.place),
        "user_agent" => event["user_agent"] || visitor.user_agent,
        "referrer" => error_referrer(event, visitor),
        # A crawl is nobody's (mettr refuses one with a user).
        "user_id" => (event["type"] == "crawl") ? nil : event["user_id"] || visitor.user_id,
        "props" => (props.nil? || props.empty?) ? nil : props.transform_keys(&:to_s)
      ).compact

      full = @mutex.synchronize do
        @events << kept
        @events.size >= Contract::BATCH
      end

      schedule(full)
    end

    # A subscription of the app's own billing, as it is now, for MRR when
    # mettr does not read the billing itself (not Stripe, Paddle or Polar).
    # Send it whenever it changes, and every subscription once for the
    # history. status: active or past_due (both pay), trialing, paused,
    # canceled; amount: each cycle, before tax, in the main unit.
    def subscription(id:, status:, amount:, currency:, interval: "month", interval_count: 1, user_id: nil, plan: nil,
      started_at: nil, canceled_at: nil, changed_at: nil)
      return unless @enabled

      item = {
        "id" => id, "status" => status, "amount" => amount, "currency" => currency, "interval" => interval,
        "interval_count" => interval_count, "user_id" => user_id, "plan" => plan,
        "started_at" => moment(started_at), "canceled_at" => moment(canceled_at), "changed_at" => moment(changed_at)
      }.compact

      @mutex.synchronize { @subscriptions << item }
      schedule(false)
    end

    # Sends what has been collected, now; what a serverless function calls before it ends.
    def flush
      events, subscriptions = @mutex.synchronize do
        taken = [@events, @subscriptions]
        @events = []
        @subscriptions = []
        taken
      end

      sent_events = events.empty? || send_events(events)
      sent_subscriptions = subscriptions.empty? ||
        post(Contract::PATHS[:subscriptions], "subscriptions", subscriptions, Contract::SUBSCRIPTIONS_BATCH)

      sent_events && sent_subscriptions
    end

    # Sends events now, in batches of 100, as mettr's ingest API takes them.
    def send_events(events)
      post(Contract::PATHS[:events], "events", events, Contract::BATCH)
    end

    # History (POST /api/v1/import), in batches of 1,000: each with ts and source_id.
    def import(events)
      post(Contract::PATHS[:import], "events", events, Contract::IMPORT_BATCH)
    end

    # A change under the traffic chart, from a deploy script or CI.
    def annotation(title, url: nil, ts: nil)
      request(Contract::PATHS[:annotations], {"title" => title, "url" => url, "ts" => moment(ts)}.compact)
    end

    # Whether a user agent is a crawler's, as the middleware reads it. The
    # pattern is long and the same few agents come back, so each answer is
    # kept (up to CRAWLER_ANSWERS, then the list starts again).
    def crawler?(user_agent)
      return false unless @track[:crawlers] && !user_agent.nil?

      @answers_mutex.synchronize do
        @answers.fetch(user_agent) do
          @answers.clear if @answers.size >= Contract::CRAWLER_ANSWERS
          @answers[user_agent] = @crawler_pattern.match?(user_agent)
        end
      end
    end

    # Whether a URL or path is one mettr sends nothing for (a * matches anything).
    def ignores?(url)
      return false if url.nil?

      path = path_of(url)
      # Without FNM_PATHNAME a * matches across slashes too, as Laravel's Request::is does.
      @ignore.any? { |pattern| File.fnmatch?("/#{pattern.sub(%r{\A/+}, "")}", path) }
    end

    # Whether a path is under the proxy path.
    def proxy?(url)
      return false if @proxy_path.nil? || url.nil?

      path_of(url).start_with?("/#{@proxy_path}/")
    end

    # What a middleware calls once the response is known: a crawler's
    # request becomes a crawl, a 404 an error, and a sample of requests sends
    # its response time. mettr's own proxy path sends none.
    def finished(status:, ms:, route:, visitor:)
      return if proxy?(visitor.url)

      if crawler?(visitor.user_agent)
        # Its status says a 404 too: no error beside it.
        crawl(status, visitor)
      elsif status == 404 && @track[:not_found]
        error("404", nil, visitor)
      end

      return unless @response_time_sample.positive? && @random.call < @response_time_sample

      event("response_time", {"ms" => ms.round, "route" => route || "(none)", "status" => status}, visitor)
    end

    # The script tag's attributes, or nil while mettr is off.
    def script_attributes
      return nil if !@enabled || !present?(@public_key)
      return {"data-key" => @public_key, "src" => @endpoint + Contract::PATHS[:script]} if @proxy_path.nil?

      {"data-key" => @public_key, "data-api" => "/#{@proxy_path}/events", "src" => "/#{@proxy_path}/script.js"}
    end

    # The tag for the page's <head>; empty while mettr is off.
    def script_tag
      attributes = script_attributes
      return "" if attributes.nil?

      "<script defer#{attributes.map { |name, value| " #{name}=\"#{CGI.escapeHTML(value)}\"" }.join}></script>"
    end

    # GET {proxy}/script.js: mettr's browser script from your own domain,
    # fetched once an hour and kept in memory. While mettr cannot be reached
    # the page gets an empty script, tried again in a minute.
    # Answers [status, headers, body], as Rack does.
    def proxy_script
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      if @script.nil? || @script[1] <= now
        status, body = @transport.get(@endpoint + Contract::PATHS[:script], @timeout)
        return javascript("/* mettr is unavailable */", Contract::SCRIPT_RETRY_SECONDS) unless (200..299).cover?(status)

        @script = [body, now + Contract::SCRIPT_CACHE_SECONDS]
      end

      javascript(@script[0], Contract::SCRIPT_CACHE_SECONDS)
    end

    # POST {proxy}/events: the browser script's events, through your own
    # domain. They go on with the secret key, carrying what only your server
    # knows: the visitor's address and browser as they reached you, and the
    # signed-in user. So only what a browser may say passes: the types and
    # fields of the public key, never a time, a user, an address or revenue.
    # Answers [status, body].
    def proxy_events(raw, visitor)
      return [413, {"message" => "The body is too large."}] if raw.bytesize > Contract::PROXY_MAX_BYTES

      body = begin
        JSON.parse(raw)
      rescue JSON::ParserError
        nil
      end

      return [403, {"message" => "Not this site's key."}] if !present?(@public_key) || !body.is_a?(Hash) || body["key"] != @public_key

      items = body["events"].is_a?(Array) ? body["events"] : [body]
      accepted = 0

      items.first(Contract::PROXY_MAX_EVENTS).each do |item|
        next unless item.is_a?(Hash) && Contract::PROXY_TYPES.include?(item["type"])

        kept = item.slice(*Contract::PROXY_FIELDS)
        kept["url"] = item["url"].is_a?(String) ? item["url"] : nil
        record(kept, visitor)
        accepted += 1
      end

      [202, {"accepted" => accepted}]
    end

    private

    # An error's referrer as mettr takes it: the visitor's, unless the event
    # names its own; none for an empty one or one too long. mettr strips its
    # secrets before it keeps it.
    def error_referrer(event, visitor)
      referrer = event["referrer"] || ((event["type"] == "error") ? visitor.referrer : nil)

      referrer if referrer && !referrer.empty? && referrer.length <= MAX_REFERRER
    end

    def schedule(now)
      return flush if now
      return if @flush_interval <= 0

      @mutex.synchronize do
        return if @thread&.alive?

        @thread = Thread.new do
          sleep @flush_interval
          flush
        end
      end
    end

    def post(path, key, items, size)
      return false if items.empty?

      # Every batch is sent, even after one fails.
      items.each_slice(size).map { |batch| request(path, {key => batch}) }.all?
    end

    def request(path, body)
      return false unless present?(@secret_key)

      status = @transport.post(
        @endpoint + path,
        JSON.generate(body),
        {
          "Authorization" => "Bearer #{@secret_key}",
          "Content-Type" => "application/json",
          "Accept" => "application/json",
          "User-Agent" => "mettr-ruby/#{VERSION}"
        },
        @timeout
      )
      return true if (200..299).cover?(status)

      @on_error&.call(status.zero? ? "mettr could not be reached on #{path}" : "mettr answered #{status} on #{path}")
      false
    end

    def javascript(body, max_age)
      [200, {"content-type" => "application/javascript; charset=utf-8", "cache-control" => "public, max-age=#{max_age}"}, body]
    end

    def path_of(url)
      path = URI.parse(url).path
      (path.nil? || path.empty?) ? "/" : path
    rescue URI::InvalidURIError
      url.split(/[?#]/).first.to_s
    end

    def moment(time)
      time&.to_time&.utc&.strftime("%Y-%m-%dT%H:%M:%SZ")
    end

    def flag(value)
      return nil if value.nil? || value.empty?

      %w[1 true yes on].include?(value.downcase)
    end

    def present?(value)
      !value.nil? && !value.empty?
    end
  end
end
