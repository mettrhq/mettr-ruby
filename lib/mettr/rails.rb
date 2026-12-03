# frozen_string_literal: true

require "rails/railtie"

module Mettr
  # Rails: the Rack middleware at the top of the stack, the route of each
  # request, unhandled exceptions from Rails' error reporter, sign-ins
  # through Warden (Devise), and mettr_script_tag in views.
  #
  # Settings in config/initializers/mettr.rb:
  #
  #   Mettr.configure do |config|
  #     config.user = ->(env) { env["warden"]&.user&.id }
  #     config.staff = ->(env) { env["warden"]&.user&.admin? }
  #   end
  class Railtie < ::Rails::Railtie
    initializer "mettr.middleware" do |app|
      # Off in development and test unless METTR_ENABLED says otherwise.
      Mettr.defaults[:enabled] = false unless ::Rails.env.production? || ENV.key?("METTR_ENABLED")

      app.middleware.insert(0, Mettr::RailsMiddleware)
    end

    initializer "mettr.routes" do
      ActiveSupport::Notifications.subscribe("start_processing.action_controller") do |*, payload|
        Mettr::Routes.note(payload[:request])
      end
    end

    initializer "mettr.errors" do
      ::Rails.error.subscribe(Mettr::ErrorSubscriber.new)
    end

    initializer "mettr.view" do
      ActiveSupport.on_load(:action_view) { include Mettr::ViewHelper }
    end

    config.after_initialize do
      Mettr::Logins.install
    end
  end

  # The route a controller matched (/posts/:id), for the response time sample.
  module Routes
    def self.note(request)
      env = Thread.current[Mettr::Rack::ENV_KEY]
      pattern = request.respond_to?(:route_uri_pattern) ? request.route_uri_pattern : nil
      return if env.nil? || pattern.nil?

      env["mettr.route"] = pattern.delete_suffix("(.:format)")
    end
  end

  # The Rack middleware with the settings of Mettr.configure, read per request.
  class RailsMiddleware
    def initialize(app)
      @app = app
    end

    def call(env)
      configuration = Mettr.configuration

      Mettr::Rack.new(
        @app,
        user: configuration.user,
        staff: configuration.staff,
        trust_forwarded: configuration.trust_forwarded
      ).call(env)
    end
  end

  # Rails' error reporter: an exception the app did not handle, by its class.
  class ErrorSubscriber
    def report(error, handled:, **)
      return if handled

      Mettr.client.exception(error, Mettr.current_visitor)
    end
  end

  # Sign-ins through Warden (Devise), as the user's login event.
  module Logins
    def self.install
      return unless defined?(::Warden::Manager)

      ::Warden::Manager.after_authentication do |user, _auth, _options|
        next unless Mettr.configuration.track_logins

        id = user.respond_to?(:id) ? user.id.to_s : nil
        Mettr.client.record({"type" => "event", "name" => "login", "user_id" => id}, Mettr.current_visitor)
      end
    end
  end

  # <%= mettr_script_tag %> in the layout's <head>.
  module ViewHelper
    def mettr_script_tag
      # Built and escaped by the client.
      Mettr.client.script_tag.html_safe
    end
  end
end
