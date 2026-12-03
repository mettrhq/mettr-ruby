# frozen_string_literal: true

source "https://rubygems.org"

gemspec

gem "minitest", "~> 6.1"
gem "rack-test", "~> 2.3"
gem "rails", "~> 8.1"
gem "rake", "~> 13.3"
# rails pulls rdoc, which pulls rbs; rbs 4.2 wants Ruby 3.3, and CI tests
# on 3.2 too, the oldest the gem supports.
gem "rbs", "< 4.2"
gem "simplecov", "~> 1.3", require: false
gem "standard", "~> 1.57", require: false
gem "sqlite3", "~> 2.8"
