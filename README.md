# mettr for Ruby

Live analytics for websites and SaaS products: who is on your site right
now, what they do, where they came from and what broke, with no delay.
This gem sends a Ruby app's side of it to [mettr](https://mettr.app): your
product's own events, crawlers' visits (search engines and AI crawlers
seldom run the browser script), 404s, exceptions, response times and
subscriptions, and serves the browser script from your own domain.

```ruby
gem "mettr"
```

Ruby 3.2 or later, no dependencies. Rails is set up on its own; any other
Rack app (Sinatra, Roda, Hanami) adds the middleware.

## Settings

The client reads the environment; `Mettr.configure` wins.

| variable | what |
|---|---|
| `METTR_SECRET_KEY` | the site's secret key (mettr, the site's settings, Tracking); keep it on the server |
| `METTR_PUBLIC_KEY` | the site's public key, for the script tag and the proxy |
| `METTR_ENABLED` | `true` or `false`; by default on once a key is set (Rails: only in production) |
| `METTR_PROXY_PATH` | the first-party path, `_live` by default; empty serves the script from mettr |
| `METTR_ENDPOINT` | where mettr runs, `https://mettr.app` |

## Rails

Add the gem and the two keys: the middleware goes to the top of the stack
by itself. In the layout:

```erb
<head>
  <%= mettr_script_tag %>
</head>
```

Sign-ins through Devise (Warden) are sent as `login`, unhandled exceptions
from Rails' error reporter, and each request's route with its response
time. Who the user is, and who is staff, in `config/initializers/mettr.rb`:

```ruby
Mettr.configure do |config|
  config.user = ->(env) { env["warden"]&.user&.id }     # the default
  config.staff = ->(env) { env["warden"]&.user&.admin? }
end
```

## Rack

```ruby
require "mettr"

use Mettr::Rack, user: ->(env) { env["rack.session"]&.dig("user_id") }
```

Behind a proxy of your own whose address is `REMOTE_ADDR`, pass
`trust_forwarded: true`. In a template: `Mettr.client.script_tag`.

Behind Cloudflare, visitors are placed where it says they are: the country,
and the city once the zone adds visitor location headers. With a Worker in
front of the app that hands the place on (`withPlace` of
`@mettr/cloudflare`), set `METTR_WORKER=true`.

## Your own events

```ruby
Mettr.event("signup", {plan: "pro"}, user_id: user.id)
Mettr.revenue("order", 49.5, "EUR", {items: 2})
Mettr.client.error("PaymentFailed", {provider: "stripe"})
```

During a request they carry its page, address and browser. Props are
flat: up to 30, each a string, number, boolean or nil. Events wait a
second to go together, sent from a background thread; a script or a job
that ends calls `Mettr.client.flush`.

## Subscriptions

For MRR when your billing is your own (anything but Stripe, Paddle or
Polar, which mettr reads itself), send each subscription whenever it
changes, and every one once for the history:

```ruby
Mettr.subscription(
  id: subscription.id.to_s,
  status: "active",           # active, past_due, trialing, paused, canceled
  amount: 19,                 # each cycle, before tax, in the main unit
  currency: "USD",
  interval: "month",          # day, week, month, year
  user_id: user.id.to_s,
  plan: "Pro"
)
```

## Your MCP server

If your app runs an MCP server, mettr shows how AI assistants use it:
calls, tools, clients, failures and time. Put `Mettr::Mcp` before the
server's own auth, so a 401 that sends a client to sign in counts too:

```ruby
# Rails: config/application.rb
config.middleware.use Mettr::Mcp, path: "/mcp"   # errors: true keeps failed calls' messages

# Rack
use Mettr::Mcp, path: "/mcp", user: ->(env) { env["warden"]&.user&.id }
```

`path:` takes a string, a regexp, or `nil` for every request that reaches
it. The user is read once the server has answered (Mettr.configure's
`user`, else Warden's). Each handshake, tool call, resource read and
prompt becomes an `mcp.*` event with the client (Claude, ChatGPT,
Cursor...), how it ended and how long it took. Only the tool's,
resource's or prompt's name is sent, never the arguments or the result,
and nothing of the assistant's address or user agent. A failed call's
message is sent only with `errors: true` (it may quote the user), cut to
200 characters; the session id only as a hash. `Mettr::Rack` sends no
crawl, 404 or timing for the path. Read with Pro: see
[MCP analytics](https://mettr.app/docs/mcp-analytics).

## History and deploys

```ruby
Mettr.client.import(rows)     # each with ts and source_id: a second run adds nothing
Mettr.client.annotation("Deployed v2.4", url: "https://github.com/acme/app/releases/v2.4")
```

## What is sent on its own

- A crawler's request: its page and status, as a crawl (mettr names the
  crawler and checks it against its owner's network).
- A person's 404, as an error.
- An exception, by its class only, never its message; a client's error
  (a status under 500) is not one.
- With each error, the page the visitor came from (the `Referer` header),
  so mettr tells a broken link on your own site from a scanner's guess;
  mettr strips it of tokens and signatures before keeping it.
- One request in twenty's response time, by route.
- Nothing for `/up` (`ignore`), for staff, or while mettr is off.

Sending never raises into your app: a failed batch answers `false` and is
told to `on_error`, without its events.

## License

MIT
