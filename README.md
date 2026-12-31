# SpinNotify (`spin-notify`)

Render a notification once and send it by email (Resend) or Telegram, directly or through a durable queue, on CRuby and Spinel.

## Installation

Add to your `Gemfile`:

```ruby
gem "spin-notify"
```

Direct rendering and delivery need no other Ruby Spins gem. Queued delivery (`require "spin_notify/later"`) uses `spin-jobs` and `spin-off`.

## Usage

Supply a template object (`#subject(event)` and `#lines(event)`), a recipient resolver (`#resolve(channel, recipient)`), and an explicit email `sender:`:

```ruby
require "spin_notify"
require "spin_notify/resend"

class AppTemplates
  def subject(event)
    case event.template
    when "booking_confirmation" then "Booking confirmed: #{event.field("date")}"
    else raise SpinNotify::Invalid, "unknown template #{event.template}"
    end
  end

  def lines(event)
    case event.template
    when "booking_confirmation"
      ["Hello #{event.field("guest")},", "your booking on #{event.field("date")} is confirmed."]
    else
      raise SpinNotify::Invalid, "unknown template #{event.template}"
    end
  end
end

resolver = SpinNotify::FixtureResolver.new({ "email:guest:7" => "ada@example.test" })
adapter  = SpinNotify::ResendAdapter.new(ENV.fetch("RESEND_API_KEY"), SpinNotify::NetHTTPTransport.new)
notifier = SpinNotify::Notifier.new(resolver, { "email" => adapter }, AppTemplates.new,
                                    sender: "Workshop <bookings@example.com>")

event = SpinNotify::Event.new("evt-42", "email", "guest:7", "booking_confirmation", "en",
                              { "guest" => "Ada", "date" => "2026-12-24" })
outcome = notifier.deliver(event)
```

### Durable queued delivery

```ruby
require "spinoff"
require "spin_jobs"
require "spin_notify/later"

SpinJobs.install(db)
SpinNotify::DeliveryHandler.install(db)

outbox = SpinNotify::Outbox.new(SpinJobs::Queue.new(db))
db.transaction do
  db.write("INSERT INTO bookings (guest) VALUES (?)", ["Ada"])
  outbox.deliver_later(event)
end

# In the worker process:
handler = SpinNotify::DeliveryHandler.new(worker_db, resolver, adapters, AppTemplates.new,
                                          clock: SpinJobs::SystemClock.new, sender: "Workshop <bookings@example.com>")
registry = SpinJobs::Registry.new.register(SpinNotify::HANDLER, handler)
SpinJobs::Worker.new(SpinJobs::Queue.new(worker_db), registry).run
```

## Outcomes & Guarantees

Every adapter returns a `SpinNotify::Outcome` (`accepted`, `permanent`, `transient`, or `uncertain`) with no recipient address, token, or message text:

- **Events carry references, never addresses or credentials.** The resolver maps `(channel, recipient)` at delivery time so opt-outs take effect even for already-queued notifications.
- **Resend (`Idempotency-Key`):** Sends the event/delivery key as `Idempotency-Key` (kept 24 hours by Resend), so retrying an `uncertain` email is `retry_safe` and will not send twice within that window.
- **Telegram crash window:** Telegram's Bot API has **no idempotency key**. A crash or lost response after Telegram accepts a message (`uncertain`, `retry_safe == false`) can send twice if retried. `DeliveryHandler` fails uncertain Telegram deliveries immediately for operator reconciliation (`SpinNotify::Ops`).
- **Delivery semantics:** At least once, never exactly once. `spin_notify_deliveries` records accepted keys so reruns after a crash between recording and `finish` skip resending.
- **Native TLS builds:** `spin_notify/http.rb` explicitly requires `"openssl"` so Spinel native binaries link TLS.

## Limits & Out of Scope

- Live provider verification against real Resend and Telegram accounts requires credentials and approval before releasing `0.1.0`; CI verifies against fakes and local loopback HTTP/TLS servers only.
- Out of scope: SMTP (lives in `spin-mail`), push notifications, SMS, attachments, marketing email, and unsubscribe pages.

## Verification

```sh
./bin/lint
./bin/verify --index
bundle install
./bin/strict
./bin/check_later
```

Tested on CRuby 3.4 / 4.1 and Spinel `2026.12.22.1`.

## License

MIT
