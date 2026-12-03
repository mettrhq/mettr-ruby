# frozen_string_literal: true

require "simplecov"
SimpleCov.start do
  skip "/test/"
  skip "/vendor/"
  enable_coverage :branch
  minimum_coverage line: 100, branch: 100
end

require "json"
require "minitest/autorun"
require "mettr"

# Answers as told and keeps what was sent; mettr's script is "/* s */".
class FakeTransport
  attr_reader :sent, :gets
  attr_accessor :status, :script

  def initialize(status = 202, script = [200, "/* s */"])
    @status = status
    @script = script
    @sent = []
    @gets = 0
  end

  def post(url, body, headers, _timeout)
    @sent << [url, JSON.parse(body), headers]
    @status
  end

  def get(_url, _timeout)
    @gets += 1
    @script
  end

  def events
    @sent.select { |url, _, _| url.end_with?("/api/v1/events") }.flat_map { |_, body, _| body["events"] }
  end
end

module ClientHelpers
  ENV_NAMES = %w[METTR_SECRET_KEY METTR_PUBLIC_KEY METTR_ENDPOINT METTR_ENABLED METTR_PROXY_PATH].freeze

  def setup
    @saved_env = ENV_NAMES.to_h { |name| [name, ENV.delete(name)] }
    @transport = FakeTransport.new
  end

  def teardown
    ENV_NAMES.each { |name| @saved_env[name].nil? ? ENV.delete(name) : ENV[name] = @saved_env[name] }
  end

  # A client that is on, with both keys, sending only on flush.
  def client(**options)
    Mettr::Client.new(
      secret_key: "sk_test", public_key: "pk_test", enabled: true, flush_interval: 0, random: -> { 1.0 },
      transport: @transport, **options
    )
  end

  # Events with a response time's milliseconds as 0: the clock is the machine's.
  def untimed(events)
    events.map { |event| event["props"]&.key?("ms") ? event.merge("props" => event["props"].merge("ms" => 0)) : event }
  end
end
