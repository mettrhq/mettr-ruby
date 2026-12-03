# frozen_string_literal: true

require_relative "lib/mettr/version"

Gem::Specification.new do |spec|
  spec.name = "mettr"
  spec.version = Mettr::VERSION
  spec.authors = ["mettr"]
  spec.summary = "Live analytics for websites and SaaS products: mettr for Ruby, Rack and Rails"
  spec.description = "Sends a Ruby app's side of mettr's live analytics: the product's own events, " \
    "crawlers' visits, 404s, exceptions, response times and subscriptions, and serves the browser " \
    "script from your own domain."
  spec.homepage = "https://mettr.app"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.2"
  spec.metadata = {
    "homepage_uri" => "https://mettr.app",
    "documentation_uri" => "https://mettr.app/docs/ruby",
    "source_code_uri" => "https://github.com/mettrhq/mettr-ruby",
    "rubygems_mfa_required" => "true"
  }
  spec.files = Dir["lib/**/*.rb", "README.md", "LICENSE"]
  spec.require_paths = ["lib"]
end
