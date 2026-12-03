# frozen_string_literal: true

source "https://rubygems.org"

gemspec

gem "minitest", "~> 6.1"
gem "rack-test", "~> 2.3"
gem "rails", "~> 8.1"
gem "rake", "~> 13.3"
gem "simplecov", "~> 1.2.0", require: false
# CI tests on Ruby 3.2 too, the oldest the gem supports: these are the last
# versions of gems the tools pull (rails, standard) that still install there.
gem "parallel", "< 2"
gem "rbs", "< 4.2"
gem "standard", "~> 1.57", require: false
gem "sqlite3", "~> 2.8"
