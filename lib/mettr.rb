# frozen_string_literal: true

require "mettr/version"
require "mettr/contract"
require "mettr/ip"
require "mettr/place"
require "mettr/transport"
require "mettr/client"
require "mettr/rack"
require "mettr/mcp"

# mettr for Ruby: live analytics for websites and SaaS products. Mettr.client
# sends the app's own events, crawlers' visits, 404s, exceptions and
# subscriptions; Mettr::Rack and, in Rails, the Railtie send what a request
# shows on their own.
module Mettr
  # Settings for Mettr.client and the Rails integration.
  class Configuration
    attr_accessor :user, :staff, :trust_forwarded, :track_logins, :options

    def initialize
      @user = nil
      @staff = nil
      @trust_forwarded = false
      @track_logins = true
      @options = {}
    end
  end

  class << self
    # Client options set by an integration before the app's own (Rails:
    # off outside production).
    def defaults
      @defaults ||= {}
    end

    def configuration
      @configuration ||= Configuration.new
    end

    # Mettr.configure { |config| config.options = {secret_key: ...}; config.user = ->(env) { ... } }
    def configure
      yield configuration
      @client = nil
    end

    # The app's one client, from the environment and Mettr.configure.
    def client
      @client ||= Client.new(**defaults, **configuration.options)
    end

    # Forgets the client and the settings (tests).
    def reset!
      @client = nil
      @configuration = nil
      @defaults = nil
    end

    # Mettr.event("signup", {plan: "pro"}, user_id: current_user.id)
    def event(name, props = nil, user_id: nil)
      client.record({"type" => "event", "name" => name, "props" => props, "user_id" => user_id&.to_s}, current_visitor)
    end

    # Mettr.revenue("order", 49.5, "EUR", {items: 2})
    def revenue(name, amount, currency, props = nil, user_id: nil)
      client.record(
        {"type" => "revenue", "name" => name, "revenue" => {"amount" => amount, "currency" => currency}, "props" => props,
         "user_id" => user_id&.to_s},
        current_visitor
      )
    end

    # A subscription of your own billing, as it is now (Client#subscription).
    def subscription(**)
      client.subscription(**)
    end

    # The visitor of the request being served, when there is one.
    def current_visitor
      env = Thread.current[Mettr::Rack::ENV_KEY]
      env && Mettr::Rack.new(nil, user: configuration.user, staff: configuration.staff,
        trust_forwarded: configuration.trust_forwarded).visitor(env)
    end
  end
end

# In a Rails app Bundler requires the gem after Rails, and the Railtie loads;
# elsewhere it never does. One process runs one of the two: rails_test.rb
# requires mettr/rails itself.
# :nocov:
require "mettr/rails" if defined?(Rails::Railtie)
# :nocov:
