# frozen_string_literal: true

require_relative "test_helper"
require "rails"
require "action_controller/railtie"
require "action_view/railtie"
require "rack/test"
require "mettr/rails"

module Warden
  # Warden's hooks, as far as the Railtie uses them.
  class Manager
    def self.hooks = (@hooks ||= [])

    def self.after_authentication(&block) = hooks << block
  end
end

class DummyApp < Rails::Application
  config.root = __dir__
  config.eager_load = false
  config.logger = Logger.new(nil)
  config.secret_key_base = "x" * 64
  config.hosts.clear
  config.action_dispatch.show_exceptions = :all
  config.consider_all_requests_local = false
end

class PostsController < ActionController::Base
  def show = render(plain: "post")

  def boom = raise(KeyError, "secret")

  def handled
    Rails.error.handle { raise ArgumentError, "kept" }
    render plain: "ok"
  end

  def page = render(inline: "<%= mettr_script_tag %>")
end

ENV["METTR_ENABLED"] = "true"
DummyApp.initialize!
ENV.delete("METTR_ENABLED")
DummyApp.routes.draw do
  get "posts/:id", to: "posts#show"
  get "boom", to: "posts#boom"
  get "handled", to: "posts#handled"
  get "page", to: "posts#page"
end

class RailsTest < Minitest::Test
  include ClientHelpers
  include Rack::Test::Methods

  def setup
    super
    transport = @transport
    Mettr.configure do |config|
      config.options = {secret_key: "sk", public_key: "pk", enabled: true, flush_interval: 0, transport: transport, random: -> { 0.0 }}
      config.user = ->(env) { env["HTTP_X_USER"] }
      config.staff = ->(env) { env["HTTP_X_STAFF"] == "1" }
    end
  end

  def app = DummyApp

  def test_sends_routes_crawls_and_unhandled_exceptions_only
    get "/posts/1", {}, "HTTP_X_USER" => "42"
    header "User-Agent", "Bytespider"
    get "/posts/2"
    header "User-Agent", nil
    get "/boom"
    get "/handled"
    get "/posts/3", {}, "HTTP_X_STAFF" => "1"
    Mettr.client.flush

    assert_equal [
      ["event", "response_time", {"ms" => 0, "route" => "/posts/:id", "status" => 200}, "42"],
      ["crawl", nil, {"status" => 200}, nil],
      ["event", "response_time", {"ms" => 0, "route" => "/posts/:id", "status" => 200}, nil],
      ["error", "exception", {"class" => "KeyError"}, nil],
      ["event", "response_time", {"ms" => 0, "route" => "/boom", "status" => 500}, nil],
      ["event", "response_time", {"ms" => 0, "route" => "/handled", "status" => 200}, nil]
    ], untimed(@transport.events).map { |e| [e["type"], e["name"], e["props"], e["user_id"]] }
  end

  def test_writes_the_script_tag_and_serves_the_proxy
    get "/page"
    assert_equal '<script defer data-key="pk" data-api="/_live/events" src="/_live/script.js"></script>', last_response.body

    get "/_live/script.js"
    assert_equal "/* s */", last_response.body
  end

  def test_an_exception_outside_a_request_is_reported_without_a_visitor
    Rails.error.report(IOError.new("x"), handled: false)
    Mettr.client.flush

    assert_equal [{"type" => "error", "name" => "exception", "props" => {"class" => "IOError"}}], @transport.events
  end

  def test_a_sign_in_through_warden_is_the_users_login
    Warden::Manager.hooks.each { |hook| hook.call(Struct.new(:id).new(7), nil, {}) }
    Warden::Manager.hooks.each { |hook| hook.call(Object.new, nil, {}) }
    Mettr.configuration.track_logins = false
    Warden::Manager.hooks.each { |hook| hook.call(Struct.new(:id).new(8), nil, {}) }
    Mettr.client.flush

    assert_equal [{"type" => "event", "name" => "login", "user_id" => "7"}, {"type" => "event", "name" => "login"}], @transport.events
  end

  def test_a_route_is_noted_only_during_a_request_that_matched_one
    env = {}
    request = Struct.new(:route_uri_pattern)

    Mettr::Routes.note(request.new("/posts/:id(.:format)"))
    Thread.current[Mettr::Rack::ENV_KEY] = env
    Mettr::Routes.note(Object.new)
    Mettr::Routes.note(request.new(nil))
    assert_empty env

    Mettr::Routes.note(request.new("/posts/:id(.:format)"))
    assert_equal({"mettr.route" => "/posts/:id"}, env)
  ensure
    Thread.current[Mettr::Rack::ENV_KEY] = nil
  end

  def test_off_outside_production_unless_told
    Mettr.reset!
    initializer = Mettr::Railtie.initializers.find { |item| item.name == "mettr.middleware" }
    initializer.run(Struct.new(:middleware).new(Struct.new(:insert).new(nil)).tap { |stub| def stub.middleware = Class.new { def insert(*) = nil }.new })

    refute Mettr.client.enabled
  ensure
    Mettr.reset!
  end

  def test_no_logins_without_warden
    hidden = Object.send(:remove_const, :Warden)
    assert_nil Mettr::Logins.install
  ensure
    Object.const_set(:Warden, hidden)
  end
end
