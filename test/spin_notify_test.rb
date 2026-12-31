# Notification parity checks: offline rendering with app-supplied templates,
# RecordingAdapter, Notifier, TelegramAdapter, ResendAdapter, and NetHTTPTransport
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
  "email:guest:9" => "not an address"
})

STATE = { failures: 0 }

def check(label, actual, expected)
  ok = actual == expected
  STATE[:failures] += 1 unless ok
  suffix = ok ? nil : "\n     expected: #{expected}"
  puts "#{ok ? "ok  " : "FAIL"} #{label}: #{actual}#{suffix}"
end

def booking(channel, locale = "en", payload = { "guest" => "Ada", "date" => "2026-12-24", "seats" => "2" })
  SpinNotify::Event.new("evt-booking-42-#{channel}", channel, "guest:7", "booking_confirmation", locale, payload)
end

def response(status, body, headers = {}) = SpinNotify::HTTPResponse.new(status, headers, body)

def clean?(lines) = lines.none? { |line| SECRETS.any? { |secret| line.include?(secret) } }

def check_rendering
  clock = SpinNotify::FixtureClock.new("2026-12-12T10:00:00Z")
  check("fixture clock", clock.iso8601, "2026-12-12T10:00:00Z")

  telegram = SpinNotify.render(booking("telegram"), RESOLVER, TEMPLATES)
  check("telegram text", telegram.text.inspect,
    "\"<b>Booking confirmed: 2026-12-24</b>\\nHello Ada,\\nyour booking for 2 on 2026-12-24 is confirmed.\"")

  email = SpinNotify.render(booking("email"), RESOLVER, TEMPLATES, sender: SENDER)
  check("email headers", "#{email.from} | #{email.to} | #{email.subject}",
    "Workshop <bookings@example.test> | ada@example.test | Booking confirmed: 2026-12-24")
  check("email text", email.text.inspect,
    "\"Booking confirmed: 2026-12-24\\n\\nHello Ada,\\nyour booking for 2 on 2026-12-24 is confirmed.\\n\"")
  check("email html", email.html.inspect,
    "\"<p><strong>Booking confirmed: 2026-12-24</strong></p>\\n<p>Hello Ada,</p>\\n<p>your booking for 2 on 2026-12-24 is confirmed.</p>\"")

  ja = SpinNotify.render(booking("email", "ja", { "guest" => "山田", "date" => "12月24日", "seats" => "2" }),
    RESOLVER, TEMPLATES, sender: SENDER)
  check("unicode subject and text", "#{ja.subject} | #{ja.text.lines[3].strip}",
    "ご予約確認: 12月24日 | 12月24日 に 2 名様のご予約を承りました。")

  sneaky = SpinNotify.render(booking("telegram", "en", { "guest" => "<i>Bob</i> & \"Co\"", "date" => "d", "seats" => "1" }),
    RESOLVER, TEMPLATES)
  check("markup in data is escaped", sneaky.text.lines[1].strip, "Hello &lt;i&gt;Bob&lt;/i&gt; &amp; &quot;Co&quot;,")

  check_missing_sender
  check_invalid_events
  check_invalid_senders
end

def check_missing_sender
  message = begin
    SpinNotify.render(booking("email"), RESOLVER, TEMPLATES)
    "rendered"
  rescue SpinNotify::Invalid => e
    e.message
  end
  check("email requires explicit sender", message, "from is required")
end

def check_invalid_events
  events = [
    booking("email", "en", { "guest" => "Ada", "seats" => "2" }),
    booking("email", "en", { "guest" => "Ada", "date" => "2026\r\nBcc: all@example.test", "seats" => "2" }),
    SpinNotify::Event.new("e", "sms", "guest:7", "booking_confirmation", "en", {}),
    SpinNotify::Event.new("e", "email", "guest:8", "booking_confirmation", "en", { "guest" => "A", "date" => "d", "seats" => "1" }),
    SpinNotify::Event.new("e", "email", "guest:9", "booking_confirmation", "en", { "guest" => "A", "date" => "d", "seats" => "1" }),
    SpinNotify::Event.new("e", "email", "guest:7", "booking_confirmation", "en", {}, version: 2),
    SpinNotify::Event.new("e", "email", "guest:7", "nothing", "en", {})
  ]
  failures = events.map do |event|
    SpinNotify.render(event, RESOLVER, TEMPLATES, sender: SENDER)
    "rendered"
  rescue SpinNotify::Invalid => e
    e.message
  end
  expected = [
    "booking_confirmation needs date",
    "subject contains a line break",
    "unknown channel sms",
    "no email destination for guest:8",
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

def check_recording_and_preview
  recorder = SpinNotify::RecordingAdapter.new
  notifier = SpinNotify::Notifier.new(RESOLVER, { "telegram" => recorder, "email" => recorder }, TEMPLATES, sender: SENDER)
  alert = SpinNotify::Event.new("evt-alert-1", "telegram", "staff", "ops_alert", "en",
    { "severity" => "warn", "title" => "disk 91% full", "host" => "db1", "detail" => "/var at 91%" })
  outcomes = [booking("email"), booking("telegram"), alert, booking("email", "en", { "guest" => "Ada" })].map do |event|
    notifier.deliver(event).to_s
  end
  check("recording outcomes", outcomes.join(" | "),
    "accepted recorded id=rec-1 | accepted recorded id=rec-2 | accepted recorded id=rec-3 | permanent invalid")
  check("deliveries kept apart", recorder.messages.map { |m| "#{m.event_id}:#{m.channel}" }.join(" "),
    "evt-booking-42-email:email evt-booking-42-telegram:telegram evt-alert-1:telegram")
  check("second consumer (CLI alert)", recorder.messages[2].text.inspect,
    "\"<b>[warn] disk 91% full</b>\\ndb1: disk 91% full\\n/var at 91%\"")
  expected_log = [
    "spin_notify evt-booking-42-email email accepted recorded id=rec-1",
    "spin_notify evt-booking-42-telegram telegram accepted recorded id=rec-2",
    "spin_notify evt-alert-1 telegram accepted recorded id=rec-3",
    "spin_notify evt-booking-42-email email permanent invalid (booking_confirmation needs date)"
  ].join(" | ")
  check("notifier log", notifier.log.join(" | "), expected_log)
  check("log holds no recipient or text", clean?(notifier.log), true)

  transport = SpinNotify::FakeTransport.new([])
  adapters = {
    "telegram" => SpinNotify::TelegramAdapter.new(TOKEN, transport),
    "email" => SpinNotify::ResendAdapter.new(API_KEY, transport)
  }
  preview = [booking("telegram"), booking("email")].map { |e| SpinNotify.render(e, RESOLVER, TEMPLATES, sender: SENDER).channel }
  check("preview renders without the transport", "#{preview.join(",")} calls=#{transport.requests.length} adapters=#{adapters.size}",
    "telegram,email calls=0 adapters=2")
end

def check_telegram_adapter
  message = SpinNotify.render(booking("telegram"), RESOLVER, TEMPLATES)
  transport = SpinNotify::FakeTransport.new([response(200, "{\"ok\":true,\"result\":{\"message_id\":555,\"chat\":{\"id\":4242}}}")])
  adapter = SpinNotify::TelegramAdapter.new(TOKEN, transport, "https://api.telegram.test")
  outcome = adapter.deliver(message)
  sent = transport.requests[0]
  check("telegram url", sent.url.sub(TOKEN, "TOKEN"), "https://api.telegram.test/botTOKEN/sendMessage")
  check("telegram body", sent.body,
    "{\"chat_id\":\"4242\",\"text\":\"<b>Booking confirmed: 2026-12-24</b>\\nHello Ada,\\nyour booking for 2 on 2026-12-24 is confirmed.\"," \
    "\"parse_mode\":\"HTML\",\"link_preview_options\":{\"is_disabled\":true}}")
  check("telegram accepted", outcome.to_s, "accepted sent status=200 id=555")

  results = telegram_cases.map do |label, answer|
    "#{label} => #{SpinNotify::TelegramAdapter.new(TOKEN, SpinNotify::FakeTransport.new([answer])).deliver(message)}"
  end
  expected_cases = [
    "ok:false in a 200 => permanent rejected_400 status=200",
    "blocked by the user => permanent rejected_403 status=403",
    "throttled => transient too_many_requests status=429 retry_after=7",
    "server error => uncertain unreadable_answer status=502",
    "malformed 200 => uncertain unreadable_answer status=200",
    "ok without a message id => uncertain no_message_id status=200",
    "timeout after sending => uncertain timeout_after_send",
    "connection refused => transient not_sent"
  ].join("\n     ")
  check("telegram outcomes", results.join("\n     "), expected_cases)

  long = SpinNotify::TelegramMessage.new("e", "1", "x" * 4097)
  idle = SpinNotify::FakeTransport.new([])
  check("text over 4096 characters is refused locally",
    "#{SpinNotify::TelegramAdapter.new(TOKEN, idle).deliver(long)} calls=#{idle.requests.length}",
    "permanent text_too_long calls=0")
  check("outcomes hold no token or text", clean?(results), true)
end

def telegram_cases
  [
    ["ok:false in a 200", response(200, "{\"ok\":false,\"error_code\":400,\"description\":\"Bad Request: chat not found\"}")],
    ["blocked by the user", response(403, "{\"ok\":false,\"error_code\":403,\"description\":\"Forbidden: bot was blocked by the user\"}")],
    ["throttled", response(429, "{\"ok\":false,\"error_code\":429,\"description\":\"Too Many Requests\",\"parameters\":{\"retry_after\":7}}")],
    ["server error", response(502, "<html>Bad Gateway</html>")],
    ["malformed 200", response(200, "{\"ok\":tru")],
    ["ok without a message id", response(200, "{\"ok\":true,\"result\":true}")],
    ["timeout after sending", SpinNotify::TransportError.new("no answer after sending: Net::ReadTimeout", true)],
    ["connection refused", SpinNotify::TransportError.new("connect failed: Errno::ECONNREFUSED", false)]
  ]
end

def check_resend_adapter
  message = SpinNotify.render(booking("email"), RESOLVER, TEMPLATES, sender: SENDER)
  transport = SpinNotify::FakeTransport.new([response(200, "{\"id\":\"49a3999c-0ce1-4ea6-ab68-afcd6dc2e794\"}")])
  outcome = SpinNotify::ResendAdapter.new(API_KEY, transport, "https://api.resend.test").deliver(message)
  sent = transport.requests[0]
  check("resend url", sent.url, "https://api.resend.test/emails")
  headers_s = sent.headers.map { |k, v| "#{k}: #{k == "Authorization" ? v.sub(API_KEY, "KEY") : v}" }.join(" | ")
  check("resend headers", headers_s,
    "Content-Type: application/json | Authorization: Bearer KEY | Idempotency-Key: evt-booking-42-email")
  check("resend body", sent.body,
    "{\"from\":\"Workshop <bookings@example.test>\",\"to\":[\"ada@example.test\"],\"subject\":\"Booking confirmed: 2026-12-24\"," \
    "\"text\":\"Booking confirmed: 2026-12-24\\n\\nHello Ada,\\nyour booking for 2 on 2026-12-24 is confirmed.\\n\"," \
    "\"html\":\"<p><strong>Booking confirmed: 2026-12-24</strong></p>\\n<p>Hello Ada,</p>\\n<p>your booking for 2 on 2026-12-24 is confirmed.</p>\"}")
  check("resend accepted", outcome.to_s, "accepted sent status=200 id=49a3999c-0ce1-4ea6-ab68-afcd6dc2e794")

  ja = SpinNotify.render(booking("email", "ja", { "guest" => "山田", "date" => "12月24日", "seats" => "2" }),
    RESOLVER, TEMPLATES, sender: SENDER)
  ja_transport = SpinNotify::FakeTransport.new([response(200, "{\"id\":\"x\"}")])
  SpinNotify::ResendAdapter.new(API_KEY, ja_transport).deliver(ja)
  check("unicode survives serialization", JSON.parse(ja_transport.requests[0].body)["subject"], "ご予約確認: 12月24日")

  bad = SpinNotify::EmailMessage.new("evt-1", SENDER, "ada@@example.test", "Hi", "t", "")
  injected = SpinNotify::EmailMessage.new("evt-2", SENDER, "ada@example.test", "Hi\nBcc: x@example.test", "t", "")
  idle = SpinNotify::FakeTransport.new([])
  local = [bad, injected].map { |m| SpinNotify::ResendAdapter.new(API_KEY, idle).deliver(m).to_s }
  check("invalid address and header are refused locally", "#{local.join(" | ")} calls=#{idle.requests.length}",
    "permanent invalid_message | permanent invalid_message calls=0")

  results = resend_cases.map do |label, answer|
    "#{label} => #{SpinNotify::ResendAdapter.new(API_KEY, SpinNotify::FakeTransport.new([answer])).deliver(message)}"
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
    ["timeout after sending", SpinNotify::TransportError.new("no answer after sending: Net::ReadTimeout", true)],
    ["connect timeout", SpinNotify::TransportError.new("connect failed: Net::OpenTimeout", false)]
  ]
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
    SpinNotify::TelegramAdapter.new(TOKEN, transport, "http://127.0.0.1:#{port}").deliver(message).to_s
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
check_recording_and_preview
check_telegram_adapter
check_resend_adapter
check_real_transport
puts(STATE[:failures].zero? ? "all checks pass" : "#{STATE[:failures]} checks failed")
exit(STATE[:failures].zero? ? 0 : 1)
