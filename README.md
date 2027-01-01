# SpinNotify

Write a notification once and send it by email, LINE, Discord, Telegram or any channel you add, now or from a durable queue.
For CRuby and native [Spinel](https://github.com/rubyspins/spinel) programs.

```ruby
# Gemfile: gem "spin-notify"
require "spin_notify"
require "spin_notify/mail" # needs gem "spin-mail"

class Templates
  def subject(event) = "Booking confirmed: #{event.field("date")}"
  def lines(event) = ["Hello #{event.field("guest")},", "see you on #{event.field("date")}."]
end

class Contacts # the address for a channel, or nil: none known, or the person opted out
  def resolve(channel, recipient) = channel == "email" ? "ada@example.com" : nil
end

smtp = SpinMail::SMTP.new(host: "smtp.example.com", user: "app", password: ENV.fetch("SMTP_PASSWORD"))
adapters = { "email" => SpinNotify::MailAdapter.new(smtp, sender: "Workshop <hello@example.com>") }
notifier = SpinNotify::Notifier.new(Contacts.new, adapters, Templates.new) { |line| puts line }

event = SpinNotify::Event.new("booking-42", "email", "guest:7", "booking", "en", { "guest" => "Ada", "date" => "24 May" })
notifier.deliver(event).accepted? # => true
```

An event names its recipient (`guest:7`) and never holds an address. `event.template`, `event.locale` and `event.channel`
let templates choose the words. Raise `SpinNotify::Invalid` for an event you can't write.

## Channels

| | | Sent twice? |
| --- | --- | --- |
| `spin_notify/mail` | `MailAdapter`: any mail server, with `spin-mail` | Possible when the connection is lost right before the server's answer |
| `spin_notify/resend` | `ResendAdapter.new(key, SpinNotify::NetHTTPTransport.new, sender:)` | No, for 24 hours |
| `spin_notify/line` | `LineAdapter.new(SpinLine::Client.new(token))`, with `spin-line`: a push message to a user, group or room id | No, for 24 hours |
| `spin_notify/discord` | `DiscordAdapter.new(SpinCord::Client.new(token))`, with `spin-cord`: to a channel id, or `user:ID` for a direct message | No, for a few minutes |
| `spin_notify/telegram` | `TelegramAdapter.new(token, SpinNotify::NetHTTPTransport.new)`: a bot, to a chat id | Possible if the worker dies right after sending |

A channel is any name with an adapter, so SMS, web push or your own chat need one method:

```ruby
class ChatAdapter
  def deliver(notice) # key, to, subject, lines, locale, text and html
    chat_client.send_message(notice.to, notice.text)
    SpinNotify::Outcome.new("accepted", "sent")
  end
end
```

| Outcome | Means | In the queue |
| --- | --- | --- |
| `accepted` | The provider took it | Done |
| `transient` | Not sent | Tried again, after `retry_after:` seconds |
| `permanent` | It will never be accepted | Fails |
| `uncertain` | It may have been sent | Tried again with `retry_safe: true`, else fails for a person to check |

Outcomes and log lines hold no address, token or text.

## Queue

`require "spin_notify/later"` needs `spin-jobs` and `spin-off`. The notification is saved in the same transaction as your
data, and a worker sends it after the commit.

```ruby
SpinJobs.install(db)
SpinNotify::DeliveryHandler.install(db)

outbox = SpinNotify::Outbox.new(SpinJobs::Queue.new(db))
db.transaction do
  db[:bookings].insert(guest: "Ada")
  outbox.deliver_later(event) # nil when this event is already queued for this recipient and channel
end

# In the worker process:
handler = SpinNotify::DeliveryHandler.new(db, Contacts.new, adapters, Templates.new) { |line| puts line }
registry = SpinJobs::Registry.new.register(SpinNotify::HANDLER, handler)
SpinJobs::Worker.new(SpinJobs::Queue.new(db), registry).run
```

The address is looked up when the job runs, so opting out also stops what is already queued.
`SpinNotify::Ops` lists, retries, dismisses and prunes: see [examples/outbox_cli.rb](examples/outbox_cli.rb).

## Not included

Attachments, marketing email and unsubscribe pages.

## Verify

```sh
bin/lint
bin/strict
bin/verify --index
bin/check_later # TLS, a mail server and the queue
```

## License

MIT
