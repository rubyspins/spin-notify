# Durable delivery integration checks: bookings and their notifications in one SQLite
# database, delivered after commit by SpinJobs workers through the real adapters and a
# fake provider. Runs identically on CRuby and Spinel (unsigned and --strict-rbs).
require "fileutils"
require "spinoff"
require "spin_jobs"
require "spin_notify"
require "spin_notify/http"
require "spin_notify/telegram"
require "spin_notify/resend"
require "spin_notify/later"

DIR = ARGV.empty? ? "build/later" : ARGV[0]
FileUtils.mkdir_p(DIR)
START = 1_800_000_000_000
LEASE_MS = 60_000
SENDER = "Workshop <bookings@example.test>"

class BookingTemplates
  def subject(event)
    raise SpinNotify::Invalid, "unknown template #{event.template}" unless event.template == "booking_confirmation"

    "Booking confirmed: #{event.field("date")}"
  end

  def lines(event)
    raise SpinNotify::Invalid, "unknown template #{event.template}" unless event.template == "booking_confirmation"

    ["Hello #{event.field("guest")},", "your booking for #{event.field("seats")} on #{event.field("date")} is confirmed."]
  end
end

class ContactsResolver
  def initialize(db) = @db = db

  def resolve(channel, recipient)
    @db.single_value("SELECT destination FROM contacts WHERE recipient = ? AND channel = ? AND opted_out = 0",
      [recipient, channel])
  end
end

class FakeProvider
  def initialize(path, app_path)
    @path = path
    @app_path = app_path
    @pid = 0
  end

  def setup
    db = connect(@path)
    db.run("CREATE TABLE IF NOT EXISTS requests (id INTEGER PRIMARY KEY, provider TEXT, idem TEXT, app_lock TEXT)")
    db.run("CREATE TABLE IF NOT EXISTS messages (id INTEGER PRIMARY KEY, provider TEXT, idem TEXT)")
    db.run("CREATE TABLE IF NOT EXISTS modes (provider TEXT PRIMARY KEY, mode TEXT)")
    db.close
  end

  def mode(provider, mode_name)
    connection.write("INSERT INTO modes VALUES (?, ?) ON CONFLICT (provider) DO UPDATE SET mode = excluded.mode",
      [provider, mode_name])
  end

  def count(table, provider) = connection.single_value("SELECT count(*) FROM #{table} WHERE provider = ?", [provider])

  def locks = connection.single_value("SELECT count(*) FROM requests WHERE app_lock <> 'free'", [])

  def post(request)
    provider = request.url.include?("resend") ? "email" : "telegram"
    idem = request.headers["Idempotency-Key"].to_s
    connection.write("INSERT INTO requests (provider, idem, app_lock) VALUES (?, ?, ?)", [provider, idem, app_lock])
    reply_for(provider, idem, connection.single_value("SELECT mode FROM modes WHERE provider = ?", [provider]).to_s)
  end

  def close
    @db.close if @pid == Process.pid
    @pid = 0
  end

  private

  def reply_for(provider, idem, current_mode)
    case current_mode
    when "not_sent" then raise SpinNotify::TransportError.new("connect failed: Errno::ECONNREFUSED", false)
    when "throttle" then throttle_response(provider)
    when "reject" then reject_response(provider)
    when "timeout_after_send"
      accept(provider, idem)
      raise SpinNotify::TransportError.new("no answer after sending: Net::ReadTimeout", true)
    else
      ok_response(provider, accept(provider, idem))
    end
  end

  def throttle_response(provider)
    return SpinNotify::HTTPResponse.new(429, { "retry-after" => "20" }, "{\"name\":\"rate_limit_exceeded\"}") if provider == "email"

    SpinNotify::HTTPResponse.new(429, {}, "{\"ok\":false,\"error_code\":429,\"parameters\":{\"retry_after\":20}}")
  end

  def reject_response(provider)
    return SpinNotify::HTTPResponse.new(422, {}, "{\"name\":\"validation_error\"}") if provider == "email"

    SpinNotify::HTTPResponse.new(403, {}, "{\"ok\":false,\"error_code\":403}")
  end

  def ok_response(provider, id)
    return SpinNotify::HTTPResponse.new(200, {}, "{\"id\":\"em-#{id}\"}") if provider == "email"

    SpinNotify::HTTPResponse.new(200, {}, "{\"ok\":true,\"result\":{\"message_id\":#{id}}}")
  end

  def accept(provider, idem)
    if provider == "email"
      seen = connection.single_value("SELECT id FROM messages WHERE provider = 'email' AND idem = ?", [idem])
      return seen unless seen.nil?
    end
    connection.write("INSERT INTO messages (provider, idem) VALUES (?, ?)", [provider, idem])
    connection.last_insert_id
  end

  def app_lock
    probe = Spinoff.sqlite(@app_path, busy_timeout: 0)
    result = "free"
    begin
      probe.transaction(immediate: true) { nil }
    rescue Spinoff::DatabaseBusy
      result = "locked"
    end
    probe.close
    result
  end

  def connection
    if @pid != Process.pid
      @db = connect(@path)
      @pid = Process.pid
    end
    @db
  end
end

class CrashAfterAccept
  def initialize(inner) = @inner = inner

  def post(request)
    @inner.post(request)
    exit!(9)
  end
end

def fresh(name)
  path = "#{DIR}/#{name}.sqlite3"
  FileUtils.rm_f([path, "#{path}-wal", "#{path}-shm"])
  path
end

def connect(path) = Spinoff.sqlite(path, journal_mode: "wal", synchronous: "normal", busy_timeout: 2000)

STATE = { failures: 0, requests_before: 0 }
LOGS = []

def check(label, actual, expected)
  ok = actual == expected
  STATE[:failures] += 1 unless ok
  suffix = ok ? nil : "\n     expected: #{expected}"
  puts "#{ok ? "ok  " : "FAIL"} #{label}: #{actual}#{suffix}"
end

APP = fresh("app")
PROVIDER = fresh("provider")
TEMPLATES = BookingTemplates.new
CLOCK = SpinJobs::ManualClock.new(START)
PROVIDER_FAKE = FakeProvider.new(PROVIDER, APP)
PROVIDER_FAKE.setup

def open_app
  db = connect(APP)
  db.run("CREATE TABLE IF NOT EXISTS bookings (id INTEGER PRIMARY KEY, guest TEXT NOT NULL)")
  db.run("CREATE TABLE IF NOT EXISTS contacts (recipient TEXT NOT NULL, channel TEXT NOT NULL, destination TEXT NOT NULL, " \
         "opted_out INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (recipient, channel))")
  SpinJobs.install(db)
  SpinNotify::DeliveryHandler.install(db)
  db
end

def adapters(transport)
  {
    "telegram" => SpinNotify::TelegramAdapter.new("123:SECRET", transport, api: "https://telegram.test"),
    "email" => SpinNotify::ResendAdapter.new("re_SECRET", transport, sender: SENDER, api: "https://resend.test")
  }
end

def make_worker(db, transport = PROVIDER_FAKE)
  handler = SpinNotify::DeliveryHandler.new(db, ContactsResolver.new(db), adapters(transport), TEMPLATES, clock: CLOCK) { |line| LOGS << line }
  SpinJobs::Worker.new(
    SpinJobs::Queue.new(db, CLOCK),
    SpinJobs::Registry.new.register(SpinNotify::HANDLER, handler),
    lease_ms: LEASE_MS
  )
end

def booking_event(booking, channel, recipient = "guest:7")
  SpinNotify::Event.new("booking-#{booking}", channel, recipient, "booking_confirmation", "en",
    { "guest" => "Ada", "date" => "2026-12-24", "seats" => "2" })
end

def requests_total = PROVIDER_FAKE.count("requests", "email") + PROVIDER_FAKE.count("requests", "telegram")

def book(db, outbox, channels, recipient = "guest:7", correlation_id: nil)
  id = 0
  db.transaction do
    db.write("INSERT INTO bookings (guest) VALUES (?)", ["Ada"])
    id = db.last_insert_id
    channels.each do |channel|
      outbox.deliver_later(booking_event(id, channel, recipient), correlation_id:)
    end
    check("no provider request inside the booking transaction (booking #{id})", requests_total, STATE[:requests_before])
  end
  id
end

def state(db, booking, channel, recipient = "guest:7")
  key = SpinNotify.delivery_key(booking_event(booking, channel, recipient))
  job = db.single_value("SELECT state FROM spin_jobs WHERE key = ?", [key])
  delivery = db.single_value("SELECT state FROM #{SpinNotify::DELIVERIES_TABLE} WHERE key = ?", [key])
  "#{job.nil? ? "no job" : job}/#{delivery.nil? ? "-" : delivery}"
end

def job_id(db, booking, channel)
  db.single_value("SELECT id FROM spin_jobs WHERE key = ?", [SpinNotify.delivery_key(booking_event(booking, channel))])
end

db = open_app
db.write("INSERT INTO contacts (recipient, channel, destination) VALUES ('guest:7', 'email', 'ada@example.test'), " \
         "('guest:7', 'telegram', '4242'), ('guest:8', 'telegram', '5151')", [])
queue = SpinJobs::Queue.new(db, CLOCK)
outbox = SpinNotify::Outbox.new(queue)
worker = make_worker(db)

# 1. Rollback leaves neither booking nor notification.
begin
  db.transaction do
    db.write("INSERT INTO bookings (guest) VALUES (?)", ["Ada"])
    outbox.deliver_later(booking_event(99, "email"))
    raise ArgumentError, "payment declined"
  end
rescue ArgumentError
  nil
end
check("rollback leaves no booking and no job", "#{db.single_value("SELECT count(*) FROM bookings", [])} #{queue.counts["pending"]}", "0 0")
check("and nothing is sent", "#{worker.work_once} requests=#{requests_total}", "idle requests=0")

# 2. Commit, duplicate enqueue, correlation_id, and delivery after commit.
b1 = book(db, outbox, %w[email telegram], "guest:7", correlation_id: "req-booking-1")
check("a duplicate enqueue is a no-op", outbox.deliver_later(booking_event(b1, "email")).nil?, true)
check("one job per event, recipient and channel", queue.counts["pending"], 2)
info_b1 = queue.info(job_id(db, b1, "email"), reveal: true)
check("correlation_id forwarded", info_b1.correlation_id, "req-booking-1")
stored = info_b1.payload
check("the job holds the event, not the address or a credential",
  [stored.include?("ada@example.test"), stored.include?("SECRET"), stored.include?("guest:7")].join(","), "false,false,true")
check("delivered after commit", [worker.work_once, worker.work_once, worker.work_once].join(","), "done,done,idle")
check("states", "#{state(db, b1, "email")} #{state(db, b1, "telegram")}", "done/accepted done/accepted")
check("provider messages", "email=#{PROVIDER_FAKE.count("messages", "email")} telegram=#{PROVIDER_FAKE.count("messages", "telegram")}",
  "email=1 telegram=1")

similar = [["a/b", "c"], ["a", "b/c"]].map do |id, to|
  outbox.deliver_later(SpinNotify::Event.new(id, "telegram", to, "booking_confirmation", "en", {}), START + (365 * SpinNotify::DAY_MS))
end
check("two events whose names look alike are both queued", similar.none?(&:nil?), true)
similar.each { |id| db.write("DELETE FROM spin_jobs WHERE id = ?", [id]) }

# 3. Temporary failure recovers after a restart, honoring retry-after.
STATE[:requests_before] = requests_total
b2 = book(db, outbox, %w[email telegram])
PROVIDER_FAKE.mode("email", "throttle")
PROVIDER_FAKE.mode("telegram", "not_sent")
check("temporary failures retry", [worker.work_once, worker.work_once].join(","), "retry,retry")
check("email waits the provider's 20 s", queue.info(job_id(db, b2, "email")).run_at - CLOCK.now_ms, 20_000)
check("telegram waits the 1 s backoff", queue.info(job_id(db, b2, "telegram")).run_at - CLOCK.now_ms, 1_000)
db.close
db = open_app
queue = SpinJobs::Queue.new(db, CLOCK)
outbox = SpinNotify::Outbox.new(queue)
worker = make_worker(db)
PROVIDER_FAKE.mode("email", "ok")
PROVIDER_FAKE.mode("telegram", "ok")
CLOCK.advance(1_000)
check("after the restart, telegram is due first", [worker.work_once, worker.work_once].join(","), "done,idle")
CLOCK.advance(19_000)
check("then email", worker.work_once, :done)
check("recovered", "#{state(db, b2, "email")} #{state(db, b2, "telegram")}", "done/accepted done/accepted")

# 4. Permanent failure stops.
STATE[:requests_before] = requests_total
b3 = book(db, outbox, ["email"])
PROVIDER_FAKE.mode("email", "reject")
check("permanent failure", worker.work_once, :failed)
before_perm = requests_total
CLOCK.advance(3_600_000)
check("and stops", "#{worker.work_once} new requests=#{requests_total - before_perm}", "idle new requests=0")
check("its error kind is redacted safely", queue.info(job_id(db, b3, "email")).last_error, "SpinJobs::Permanent")

# 5. Unsubscribing after the booking suppresses the send.
STATE[:requests_before] = requests_total
b4 = book(db, outbox, ["telegram"], "guest:8")
db.write("UPDATE contacts SET opted_out = 1 WHERE recipient = 'guest:8'", [])
before_opt = requests_total
check("opted out at delivery: done, not sent",
  "#{worker.work_once} requests=#{requests_total - before_opt} #{state(db, b4, "telegram", "guest:8")}",
  "done requests=0 done/suppressed")

# 6. Crash after provider accepted: claimed again after lease expires.
PROVIDER_FAKE.mode("email", "ok")
STATE[:requests_before] = requests_total
b5 = book(db, outbox, %w[email telegram])
crashed = []
db.close
PROVIDER_FAKE.close
2.times do
  pid = fork do
    child = connect(APP)
    make_worker(child, CrashAfterAccept.new(PROVIDER_FAKE)).work_once
    exit!(0)
  end
  _, wait_status = Process.wait2(pid)
  crashed << wait_status.exitstatus
end
db = open_app
queue = SpinJobs::Queue.new(db, CLOCK)
outbox = SpinNotify::Outbox.new(queue)
worker = make_worker(db)
check("two workers died right after acceptance", crashed.join(","), "9,9")
check("their jobs are still running", "#{state(db, b5, "email")} #{state(db, b5, "telegram")}", "running/- running/-")
CLOCK.advance(LEASE_MS)
emails_before = PROVIDER_FAKE.count("messages", "email")
telegrams_before = PROVIDER_FAKE.count("messages", "telegram")
check("claimed again after the lease", [worker.work_once, worker.work_once].join(","), "done,done")
check("email: the idempotency key prevents a second message",
  "new messages=#{PROVIDER_FAKE.count("messages", "email") - emails_before} requests=#{PROVIDER_FAKE.count("requests", "email")}",
  "new messages=0 requests=6")
check("telegram: no key, so the message was sent twice (documented)",
  "new messages=#{PROVIDER_FAKE.count("messages", "telegram") - telegrams_before}", "new messages=1")

# 7. Uncertain: Resend retries on its key; Telegram fails for reconciliation.
STATE[:requests_before] = requests_total
b6 = book(db, outbox, %w[email telegram])
PROVIDER_FAKE.mode("email", "timeout_after_send")
PROVIDER_FAKE.mode("telegram", "timeout_after_send")
check("uncertain email retries, uncertain telegram fails for reconciliation",
  [worker.work_once, worker.work_once].join(","), "retry,failed")
PROVIDER_FAKE.mode("email", "ok")
emails_uncertain = PROVIDER_FAKE.count("messages", "email")
CLOCK.advance(1_000)
check("the email retry is accepted without a second message",
  "#{worker.work_once} new=#{PROVIDER_FAKE.count("messages", "email") - emails_uncertain}", "done new=0")
check("states", "#{state(db, b6, "email")} #{state(db, b6, "telegram")}", "done/accepted failed/uncertain")

# 8. Operations: counts, failed, show, dismiss, retry, prune.
ops = []
ops.concat(SpinNotify::Ops.run(queue, db, ["counts"]))
ops.concat(SpinNotify::Ops.run(queue, db, ["failed"]))
uncertain = job_id(db, b6, "telegram")
rejected = job_id(db, b3, "email")
ops.concat(SpinNotify::Ops.run(queue, db, ["show", uncertain.to_s]))
ops.concat(SpinNotify::Ops.run(queue, db, ["dismiss", uncertain.to_s, "checked with the guest: received"]))
PROVIDER_FAKE.mode("email", "ok")
ops.concat(SpinNotify::Ops.run(queue, db, ["retry", rejected.to_s]))
ops.concat(SpinNotify::Ops.run(queue, db, ["retry", rejected.to_s]))
ops << "work: #{worker.work_once}"
ops.concat(SpinNotify::Ops.run(queue, db, ["failed"]))
CLOCK.advance(31 * SpinNotify::DAY_MS)
ops.concat(SpinNotify::Ops.run(queue, db, %w[prune soon]))
ops.concat(SpinNotify::Ops.run(queue, db, %w[prune 30]))
ops.concat(SpinNotify::Ops.run(queue, db, ["counts"]))
ops.each { |line| puts "     | #{line}" }
expected_ops = [
  "pending 0 running 0 done 8 failed 2",
  "#{rejected} spin_notify/booking-#{b3}/guest:7/email failed attempts=1/6 permanent validation_error status=422",
  "#{uncertain} spin_notify/booking-#{b6}/guest:7/telegram failed attempts=1/6 uncertain timeout_after_send: reconcile",
  "#{uncertain} spin_notify/booking-#{b6}/guest:7/telegram failed attempts=1/6 uncertain timeout_after_send: reconcile",
  "  delivery: uncertain",
  "  payload: [redacted 173 bytes]",
  "job #{uncertain} dismissed",
  "job #{rejected} queued again",
  "job #{rejected} is not failed",
  "work: done",
  "no failed notifications",
  SpinNotify::Ops::USAGE,
  "pruned 10 done jobs and 9 delivery rows older than 30 days",
  "pending 0 running 0 done 0 failed 0"
].join("\n")
check("operator output", ops.join("\n"), expected_ops)

secrets = ["ada@example.test", "4242", "5151", "SECRET", "Ada", "Hello"]
check("operator output holds no address, name, token or text", ops.none? { |l| secrets.any? { |s| l.include?(s) } }, true)
check("worker logs hold none either (#{LOGS.length} lines)", LOGS.none? { |l| secrets.any? { |s| l.include?(s) } }, true)
check("every provider request ran with no app write transaction open", PROVIDER_FAKE.locks, 0)
db.close
puts(STATE[:failures].zero? ? "all checks pass" : "#{STATE[:failures]} checks failed")
exit(STATE[:failures].zero? ? 0 : 1)
