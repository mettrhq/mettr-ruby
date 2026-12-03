# CLAUDE.md

The gem `mettr` (mettr is always lower case): mettr for Ruby, with Rack
middleware and a Railtie. Part of the mettr project folder
(`~/Projects/mettr`): the app is `../www` (read its CLAUDE.md and
`docs/spec.md`, section 6, for what an SDK does), the Laravel SDK
`../laravel` is the reference for what a server SDK sends; `../python`
and `../js` (`@mettr/node`) are built the same way.

- Public, MIT. Repo `mettrhq/mettr-ruby`.
- Runs in customers' apps: Ruby 3.2+, no dependencies (`Net::HTTP`, which
  never follows a redirect; TLS verified). Never raises into the app: a
  failed batch answers false and is told to `on_error` without its events.
  Events go from a background thread after `flush_interval`; `at_exit`
  sends what is left.
- `lib/mettr/client.rb` holds what every integration shares (`finished`,
  `proxy_script`, `proxy_events`, `script_tag`, `exception`, which skips a
  status under 500); `rack.rb` reads the env, `rails.rb` adds routes,
  Rails' error reporter (unhandled only), Warden sign-ins and the view
  helper. The request's env is in `Thread.current["mettr.visitor"]` while
  it is served, so `Mettr.event` and the error subscriber find the visitor.
- `sdk-contract.json` is a copy of the app's `resources/sdk-contract.json`;
  `test/client_test.rb` holds `Contract` to it. Copy it again when the
  app's changes.
- Gates: `bundle exec standardrb lib test`, `bundle exec rake test` (100%
  line and branch coverage, SimpleCov). Ruby from Homebrew
  (`/opt/homebrew/opt/ruby/bin`), gems in `vendor/bundle`. CI on Ruby 3.2
  and 4.0.
- Published by `.github/workflows/publish.yml` on a `v*` tag through
  RubyGems Trusted Publishing, behind a `rubygems` environment the user
  approves. Never publish.

## Working with the user

Same rules as the app: reply in Russian; code, docs and commits in English;
never `git push` or publish; commit on `main` after each logical block,
Conventional Commits, no Claude attribution; Edit tool for edits.
