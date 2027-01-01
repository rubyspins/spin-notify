# Notification parity checks: offline rendering with app-supplied templates,
# Notifier, an app's own channel, TelegramAdapter, ResendAdapter, and NetHTTPTransport
# over loopback. Identical output on CRuby and Spinel (unsigned and --strict-rbs).
require "socket"
require "spin_notify"
require "spin_notify/telegram"
require "spin_notify/resend"

TOKEN = "123456:SECRET-bot-token"
API_KEY = "re_SECRET_api_key"
SENDER = "Workshop <bookings@example.test>"
SECRETS = [TOKEN, API_KEY, "ada@example.test", "4242", "Hello Ada", "Ada"].freeze

class BookingTemplates
  def subject(event)
    case event.template
    when "booking_confirmation"
      event.locale == "ja" ? "ご予約確認: #{event.field("date")}" : "Booking confirmed: #{event.field("date")}"
    when "ops_alert"
      "[#{event.field("severity")}] #{event.field("title")}"
    else
      raise SpinNotify::Invalid, "unknown template #{event.template}"
    end
  end

  def lines(event)
    case event.template
    when "booking_confirmation"
      if event.locale == "ja"
        ["#{event.field("guest")} 様", "#{event.field("date")} に #{event.field("seats")} 名様のご予約を承りました。"]
      else
        ["Hello #{event.field("guest")},", "your booking for #{event.field("seats")} on #{event.field("date")} is confirmed."]
      end
    when "ops_alert"
      ["#{event.field("host")}: #{event.field("title")}", event.field("detail")]
    else
      raise SpinNotify::Invalid, "unknown template #{event.template}"
    end
  end
end

TEMPLATES = BookingTemplates.new
RESOLVER = SpinNotify::FixtureResolver.new({
  "email:guest:7" => "ada@example.test",
  "telegram:guest:7" => "4242",
  "telegram:staff" => "-100777",
  "email:guest:9" => "not an address",
  "email:rf" => "ada@xn--e1afmkfd.xn--p1ai",
  "chat:ops" => "room-1"
})

STATE = { failures: 0 }

def check(label, actual, expected)
  ok = actual == expected
  STATE[:failures] += 1 unless ok
  suffix = ok ? nil : "\n     expected: #{expected}"
  puts "#{ok ? "ok  " : "FAIL"} #{label}: #{actual}#{suffix}"
end

def resend(transport, api: "https://api.resend.test") = SpinNotify::ResendAdapter.new(API_KEY, transport, sender: SENDER, api:)
def telegram(transport, api: "https://api.telegram.test") = SpinNotify::TelegramAdapter.new(TOKEN, transport, api:)
def notice(channel, to, subject, lines) = SpinNotify::Notice.new(key: "k", channel:, to:, subject:, lines:, locale: "en")

def booking(channel, locale = "en", payload = { "guest" => "Ada", "date" => "2026-12-24", "seats" => "2" })
  SpinNotify::Event.new("evt-booking-42-#{channel}", channel, "guest:7", "booking_confirmation", locale, payload)
end

def response(status, body, headers = {}) = SpinNotify::HTTPResponse.new(status, headers, body)

def clean?(lines) = lines.none? { |line| SECRETS.any? { |secret| line.include?(secret) } }

def check_rendering
  telegram = SpinNotify.render(booking("telegram"), RESOLVER, TEMPLATES)
  check("a notice", "#{telegram.key} #{telegram.channel} #{telegram.to} #{telegram.locale} #{telegram.subject} #{telegram.lines.length}",
    "spin_notify/evt-booking-42-telegram/guest:7/telegram telegram 4242 en Booking confirmed: 2026-12-24 2")
  email = SpinNotify.render(booking("email"), RESOLVER, TEMPLATES)
  check("text", email.text.inspect,
    "\"Booking confirmed: 2026-12-24\\n\\nHello Ada,\\nyour booking for 2 on 2026-12-24 is confirmed.\\n\"")
  check("html", email.html.inspect,
    "\"<p><strong>Booking confirmed: 2026-12-24</strong></p>\\n<p>Hello Ada,</p>\\n<p>your booking for 2 on 2026-12-24 is confirmed.</p>\"")

  ja = SpinNotify.render(booking("email", "ja", { "guest" => "山田", "date" => "12月24日", "seats" => "2" }), RESOLVER, TEMPLATES)
  check("unicode subject and text", "#{ja.subject} | #{ja.text.lines[3].strip}",
    "ご予約確認: 12月24日 | 12月24日 に 2 名様のご予約を承りました。")

  sneaky = SpinNotify.render(booking("email", "en", { "guest" => "<i>Bob</i> & \"Co\"", "date" => "d", "seats" => "1" }), RESOLVER, TEMPLATES)
  check("markup in data is escaped", sneaky.html.lines[1].strip, "<p>Hello &lt;i&gt;Bob&lt;/i&gt; &amp; &quot;Co&quot;,</p>")

  check_keys
  check_invalid_events
  check_invalid_senders
end

def key_of(id, recipient, channel = "email") = SpinNotify.delivery_key(SpinNotify::Event.new(id, channel, recipient, "t", "en", {}))

def key_error(id, recipient)
  key_of(id, recipient)
rescue SpinNotify::Invalid => e
  e.message
end

def check_keys
  check("keys tell every event, recipient and channel apart",
    [key_of("a/b", "c"), key_of("a", "b/c"), key_of("a%2Fb", "c"), key_of("予約\n1", "c"), key_of("a", "c", "chat")].join(" "),
    "spin_notify/a%2Fb/c/email spin_notify/a/b%2Fc/email spin_notify/a%252Fb/c/email " \
    "spin_notify/%E4%BA%88%E7%B4%84%0A1/c/email spin_notify/a/c/chat")
  check("keys that can't be", [key_error("", "c"), key_error("a", " "), key_error("a" * 250, "c")].join(" | "),
    "event id is empty | recipient is empty | delivery key is over 256 characters")
end

def check_invalid_events
  events = [
    booking("email", "en", { "guest" => "Ada", "seats" => "2" }),
    booking("email", "en", { "guest" => "Ada", "date" => "2026\r\nBcc: all@example.test", "seats" => "2" }),
    SpinNotify::Event.new("e", "email", "guest:8", "booking_confirmation", "en", { "guest" => "A", "date" => "d", "seats" => "1" }),
    SpinNotify::Event.new("e", "email", "guest:9", "booking_confirmation", "en", { "guest" => "A", "date" => "d", "seats" => "1" }),
    SpinNotify::Event.new("e", "email", "guest:7", "booking_confirmation", "en", {}, version: 2),
    SpinNotify::Event.new("e", "email", "guest:7", "nothing", "en", {})
  ]
  adapter = resend(SpinNotify::FakeTransport.new([]))
  failures = events.map do |event|
    adapter.deliver(SpinNotify.render(event, RESOLVER, TEMPLATES)).to_s
  rescue SpinNotify::Invalid => e
    e.message
  end
  expected = [
    "booking_confirmation needs date",
    "subject contains a line break",
    "no email destination",
    "to is not an email address",
    "event version 2 is not 1",
    "unknown template nothing"
  ].join(" | ")
  check("invalid events", failures.join(" | "), expected)
end

def check_invalid_senders
  bad_senders = ["Workshop\n <a@example.test>", "\"Work\"shop\" <a@example.test>", "nobody", "Workshop <a@example>", nil]
  results = bad_senders.map do |sender|
    SpinNotify.sender!(sender)
    "ok"
  rescue SpinNotify::Invalid => e
    e.message
  end
  expected = "from contains a line break | from name contains a quote | from is not an email address | " \
             "from is not an email address | from is required"
  check("invalid senders", results.join(" | "), expected)
end

def deliver_all(adapters, events)
  log = []
  notifier = SpinNotify::Notifier.new(RESOLVER, adapters, TEMPLATES) { |line| log << line }
  outcomes = events.map { |event| notifier.deliver(event).to_s }
  [outcomes, log]
end

# An adapter of the app's own, for a channel the gem has never heard of.
class ChatAdapter
  attr_reader :sent

  def initialize = @sent = []

  def deliver(notice)
    @sent << "#{notice.to}: #{notice.text.lines[0].strip}"
    SpinNotify::Outcome.new("accepted", "sent")
  end
end

def check_notifier
  recorder = SpinNotify::RecordingAdapter.new
  chat = ChatAdapter.new
  alert = SpinNotify::Event.new("evt-alert-1", "chat", "ops", "ops_alert", "en",
    { "severity" => "warn", "title" => "disk 91% full", "host" => "db1", "detail" => "/var at 91%" })
  unknown = SpinNotify::Event.new("evt-2", "email", "guest:8", "ops_alert", "en", {})
  events = [booking("email"), alert, booking("telegram"), unknown, booking("email", "en", { "guest" => "Ada" })]
  outcomes, log = deliver_all({ "email" => recorder, "chat" => chat }, events)
  check("outcomes", outcomes.join(" | "),
    "accepted recorded id=rec-1 | accepted sent | permanent no_adapter | permanent no_destination | permanent invalid")
  check("any channel with an adapter", chat.sent.join, "room-1: [warn] disk 91% full")
  check("recorded", recorder.notices.map(&:key).join(" "), "spin_notify/evt-booking-42-email/guest:7/email")
  expected_log = [
    "evt-booking-42-email email accepted recorded id=rec-1",
    "evt-alert-1 chat accepted sent",
    "evt-booking-42-telegram telegram permanent no_adapter",
    "evt-2 email permanent no_destination",
    "evt-booking-42-email email permanent invalid (booking_confirmation needs date)"
  ].join(" | ")
  check("log", log.join(" | "), expected_log)
  check("log holds no address or text", clean?(log), true)
  check_one_event_two_people
end

def check_one_event_two_people
  transport = SpinNotify::FakeTransport.new([response(200, "{\"id\":\"1\"}"), response(200, "{\"id\":\"2\"}")])
  events = ["guest:7", "rf"].map do |to|
    SpinNotify::Event.new("order-1", "email", to, "booking_confirmation", "en", { "guest" => "A", "date" => "d", "seats" => "1" })
  end
  outcomes, = deliver_all({ "email" => resend(transport) }, events)
  check("one event to two people: two keys", "#{outcomes.length} #{transport.requests.map { |r| r.headers["Idempotency-Key"] }.join(" ")}",
    "2 spin_notify/order-1/guest:7/email spin_notify/order-1/rf/email")
end

def check_telegram_adapter
  message = SpinNotify.render(booking("telegram"), RESOLVER, TEMPLATES)
  transport = SpinNotify::FakeTransport.new([response(200, "{\"ok\":true,\"result\":{\"message_id\":555,\"chat\":{\"id\":4242}}}")])
  outcome = telegram(transport).deliver(message)
  sent = transport.requests[0]
  check("telegram url", sent.url.sub(TOKEN, "TOKEN"), "https://api.telegram.test/botTOKEN/sendMessage")
  check("telegram body", sent.body,
    "{\"chat_id\":\"4242\",\"text\":\"<b>Booking confirmed: 2026-12-24</b>\\nHello Ada,\\nyour booking for 2 on 2026-12-24 is confirmed.\"," \
    "\"parse_mode\":\"HTML\",\"link_preview_options\":{\"is_disabled\":true}}")
  check("telegram accepted", outcome.to_s, "accepted sent status=200 id=555")
  markup = SpinNotify::FakeTransport.new([])
  check("telegram escapes data", telegram(markup).request_for(notice("telegram", "1", "a<b", ["c & \"d\""])).body.include?("<b>a&lt;b</b>\\nc &amp; &quot;d&quot;"), true)

  results = telegram_cases.map { |label, answer| "#{label} => #{telegram(SpinNotify::FakeTransport.new([answer])).deliver(message)}" }
  expected_cases = [
    "ok:false in a 200 => permanent rejected_400 status=200",
    "blocked by the user => permanent rejected_403 status=403",
    "throttled => transient too_many_requests status=429 retry_after=7",
    "throttled by a proxy => transient too_many_requests status=429 retry_after=9",
    "server error => uncertain unreadable_answer status=502",
    "malformed 200 => uncertain unreadable_answer status=200",
    "ok without a message id => uncertain no_message_id status=200",
    "timeout after sending => uncertain timeout_after_send",
    "connection refused => transient not_sent"
  ].join("\n     ")
  check("telegram outcomes", results.join("\n     "), expected_cases)
  check("outcomes hold no token or text", clean?(results), true)
  check_telegram_length
end

# "s\n" and the line: 4096 as Telegram counts them, then one more.
def check_telegram_length
  sent = SpinNotify::FakeTransport.new(Array.new(3) { response(200, "{\"ok\":true,\"result\":{\"message_id\":1}}") })
  adapter = telegram(sent)
  results = ["x" * 4094, "x" * 4095, "&" * 4094, "\u{1F600}" * 2047, "\u{1F600}" * 2048].map { |line| adapter.deliver(notice("telegram", "1", "s", [line])).code }
  check("length without markup, in UTF-16 units", results.join(" "), "sent text_too_long sent sent text_too_long")
end

def telegram_cases
  [
    ["ok:false in a 200", response(200, "{\"ok\":false,\"error_code\":400,\"description\":\"Bad Request: chat not found\"}")],
    ["blocked by the user", response(403, "{\"ok\":false,\"error_code\":403,\"description\":\"Forbidden: bot was blocked by the user\"}")],
    ["throttled", response(429, "{\"ok\":false,\"error_code\":429,\"description\":\"Too Many Requests\",\"parameters\":{\"retry_after\":7}}")],
    ["throttled by a proxy", response(429, "<html>Too Many Requests</html>", { "retry-after" => "9" })],
    ["server error", response(502, "<html>Bad Gateway</html>")],
    ["malformed 200", response(200, "{\"ok\":tru")],
    ["ok without a message id", response(200, "{\"ok\":true,\"result\":true}")],
    ["timeout after sending", SpinNotify::TransportError.new("no answer after sending: Net::ReadTimeout", true)],
    ["connection refused", SpinNotify::TransportError.new("connect failed: Errno::ECONNREFUSED", false)]
  ]
end

def check_resend_adapter
  message = SpinNotify.render(booking("email"), RESOLVER, TEMPLATES)
  transport = SpinNotify::FakeTransport.new([response(200, "{\"id\":\"49a3999c-0ce1-4ea6-ab68-afcd6dc2e794\"}")])
  outcome = resend(transport).deliver(message)
  sent = transport.requests[0]
  check("resend url", sent.url, "https://api.resend.test/emails")
  headers_s = sent.headers.map { |k, v| "#{k}: #{k == "Authorization" ? v.sub(API_KEY, "KEY") : v}" }.join(" | ")
  check("resend headers", headers_s,
    "Content-Type: application/json | Authorization: Bearer KEY | Idempotency-Key: spin_notify/evt-booking-42-email/guest:7/email")
  check("resend body", sent.body,
    "{\"from\":\"Workshop <bookings@example.test>\",\"to\":[\"ada@example.test\"],\"subject\":\"Booking confirmed: 2026-12-24\"," \
    "\"text\":\"Booking confirmed: 2026-12-24\\n\\nHello Ada,\\nyour booking for 2 on 2026-12-24 is confirmed.\\n\"," \
    "\"html\":\"<p><strong>Booking confirmed: 2026-12-24</strong></p>\\n<p>Hello Ada,</p>\\n<p>your booking for 2 on 2026-12-24 is confirmed.</p>\"}")
  check("resend accepted", outcome.to_s, "accepted sent status=200 id=49a3999c-0ce1-4ea6-ab68-afcd6dc2e794")
  ja = resend(transport).request_for(notice("email", "a@example.test", "ご予約確認", ["山田 様"]))
  check("unicode survives serialization", JSON.parse(ja.body)["subject"], "ご予約確認")

  results = resend_cases.map do |label, answer|
    "#{label} => #{resend(SpinNotify::FakeTransport.new([answer])).deliver(message)}"
  end
  expected_cases = [
    "invalid address at the provider => permanent validation_error status=422",
    "unverified sender domain => permanent validation_error status=403",
    "bad api key => permanent missing_api_key status=401",
    "throttled => transient rate_limit_exceeded status=429 retry_after=2 retry_safe",
    "daily quota => transient daily_quota_exceeded status=429 retry_after=3600 retry_safe",
    "same key, other body => permanent invalid_idempotent_request status=409",
    "same key, still running => transient concurrent_idempotent_requests status=409 retry_after=1 retry_safe",
    "provider error => uncertain application_error status=500 retry_safe",
    "unavailable, not json => uncertain http_503 status=503 retry_safe",
    "200 without an id => uncertain no_message_id status=200 retry_safe",
    "malformed 200 => uncertain no_message_id status=200 retry_safe",
    "gave up waiting => transient http_408 status=408 retry_safe",
    "timeout after sending => uncertain timeout_after_send retry_safe",
    "connect timeout => transient not_sent retry_safe"
  ].join("\n     ")
  check("resend outcomes", results.join("\n     "), expected_cases)
  check("outcomes hold no key, address or text", clean?(results), true)
end

def resend_cases
  [
    ["invalid address at the provider", response(422, "{\"statusCode\":422,\"name\":\"validation_error\",\"message\":\"Invalid to\"}")],
    ["unverified sender domain", response(403, "{\"statusCode\":403,\"name\":\"validation_error\",\"message\":\"Unverified\"}")],
    ["bad api key", response(401, "{\"statusCode\":401,\"name\":\"missing_api_key\",\"message\":\"Missing\"}")],
    ["throttled", response(429, "{\"name\":\"rate_limit_exceeded\"}", { "retry-after" => "2", "ratelimit-reset" => "1" })],
    ["daily quota", response(429, "{\"name\":\"daily_quota_exceeded\"}", { "ratelimit-reset" => "3600" })],
    ["same key, other body", response(409, "{\"name\":\"invalid_idempotent_request\"}")],
    ["same key, still running", response(409, "{\"name\":\"concurrent_idempotent_requests\"}")],
    ["provider error", response(500, "{\"name\":\"application_error\"}")],
    ["unavailable, not json", response(503, "Service Unavailable")],
    ["200 without an id", response(200, "{\"object\":\"email\"}")],
    ["malformed 200", response(200, "<html>")],
    ["gave up waiting", response(408, "timeout")],
    ["timeout after sending", SpinNotify::TransportError.new("no answer after sending: Net::ReadTimeout", true)],
    ["connect timeout", SpinNotify::TransportError.new("connect failed: Net::OpenTimeout", false)]
  ]
end

def secret_error(name, value)
  SpinNotify::Validation.secret!(name, value)
rescue ArgumentError => e
  e.message
end

def check_secrets
  check("a token with a stray line break is refused, not shown",
    [secret_error("token", "123:SECRET\n"), secret_error("token", ""), secret_error("token", "tökén")].join(" | "),
    "token has a space, line break or non-ASCII character | token is empty | token has a space, line break or non-ASCII character")
end

def check_real_transport
  answering = TCPServer.new("127.0.0.1", 0)
  silent = TCPServer.new("127.0.0.1", 0)
  closed = TCPServer.new("127.0.0.1", 0)
  closed_port = closed.addr[1]
  closed.close
  pid = fork { serve_loopback(answering, silent) }
  answering_port = answering.addr[1]
  silent_port = silent.addr[1]
  answering.close
  silent.close
  transport = SpinNotify::NetHTTPTransport.new(1, 1, 1)
  message = SpinNotify.render(booking("telegram"), RESOLVER, TEMPLATES)
  results = [answering_port, silent_port, closed_port].map do |port|
    telegram(transport, api: "http://127.0.0.1:#{port}").deliver(message).to_s
  end
  Process.kill("KILL", pid)
  Process.wait(pid)
  check("net/http transport on loopback", results.join(" | "),
    "accepted sent status=200 id=77 | uncertain timeout_after_send | transient not_sent")
end

def serve_loopback(answering, silent)
  client = answering.accept
  head = +""
  head << client.readpartial(65_536) until head.include?("\r\n\r\n")
  length = head[/content-length: (\d+)/i, 1].to_i
  body = head.split("\r\n\r\n", 2)[1].to_s
  body << client.readpartial(65_536) while body.bytesize < length
  reply = "{\"ok\":true,\"result\":{\"message_id\":77}}"
  path_ok = head.start_with?("POST /bot#{TOKEN}/sendMessage ")
  client.write("HTTP/1.1 #{path_ok ? 200 : 404} OK\r\nContent-Type: application/json\r\n" \
               "Content-Length: #{reply.bytesize}\r\nConnection: close\r\n\r\n#{reply}")
  client.close
  quiet = silent.accept
  quiet.readpartial(65_536)
  sleep 30
end

check_rendering
check_notifier
check_secrets
check_telegram_adapter
check_resend_adapter
check_real_transport
puts(STATE[:failures].zero? ? "all checks pass" : "#{STATE[:failures]} checks failed")
exit(STATE[:failures].zero? ? 0 : 1)
