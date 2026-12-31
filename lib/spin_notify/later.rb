# strict: true

# Durable delivery: Outbox#deliver_later writes the notification as a SpinJobs job in
# the caller's transaction; a worker process delivers it after commit through the same
# adapters Notifier uses synchronously. One SQLite database, no second queue.
require "json"
require "spin_jobs"
require_relative "../spin_notify"
require_relative "json_util"

module SpinNotify
  HANDLER = "spin_notify"
  DELIVERIES_TABLE = "spin_notify_deliveries"
  MAX_DELIVERY_KEY_LENGTH = 256
  DAY_MS = 86_400_000

  # The job key, stable per event, recipient and channel: enqueueing it again is a no-op,
  # and it is the provider idempotency key (Resend), so it stays under 256 characters.
  def self.delivery_key(event)
    raise Invalid, "event id is empty" if event.id.to_s.strip.empty?
    raise Invalid, "recipient is empty" if event.recipient.to_s.strip.empty?

    "#{HANDLER}/#{event.id}/#{event.recipient}/#{event.channel}"
  end

  def self.dump_event(event)
    JSON.generate({
      "v" => event.version,
      "id" => event.id,
      "channel" => event.channel,
      "recipient" => event.recipient,
      "template" => event.template,
      "locale" => event.locale,
      "payload" => event.payload
    })
  end

  def self.load_event(text)
    data = parse_json_object(text)
    raise Invalid, "unreadable event payload" if nil.equal?(data)

    raw_payload = data["payload"]
    raise Invalid, "event payload must be an object" unless Validation.hash?(raw_payload)

    payload = {}
    raw_payload.each { |key, value| payload[String(key)] = String(value) } # strict: allow JSON.parse object
    Event.new(
      String(data["id"]),
      String(data["channel"]),
      String(data["recipient"]),
      String(data["template"]),
      String(data["locale"]),
      payload,
      version: Validation.parse_uint_str(String(data["v"]), 0)
    )
  end

  class Outbox
    MAX_ATTEMPTS = 6

    def initialize(queue, max_attempts: MAX_ATTEMPTS)
      @queue = queue
      @max_attempts = max_attempts
    end

    # Queues event for delivery after the caller's transaction commits. Returns the job
    # id, or nil when the same event, recipient and channel is already queued or sent.
    # Never contacts a provider.
    def deliver_later(event, run_at_ms = nil, correlation_id: nil)
      key = SpinNotify.delivery_key(event)
      raise Invalid, "delivery key is over #{MAX_DELIVERY_KEY_LENGTH} characters" if key.length > MAX_DELIVERY_KEY_LENGTH
      raise Invalid, "unknown channel #{event.channel}" unless CHANNELS.include?(event.channel)

      @queue.enqueue(
        key,
        HANDLER,
        SpinNotify.dump_event(event),
        version: event.version,
        run_at_ms:,
        max_attempts: @max_attempts,
        correlation_id:
      )
    end
  end

  # Runs a "spin_notify" job: resolve the recipient now, render with the worker's
  # templates, deliver, and turn the outcome into the job's next state. Writes one row
  # per delivery key to spin_notify_deliveries (outside any claim transaction) so a rerun
  # after a crash can tell an accepted delivery from a new one.
  class DeliveryHandler
    attr_reader :log

    def initialize(db, resolver, adapters, templates, clock: SpinJobs::SystemClock.new, sender: nil)
      @db = db
      @resolver = resolver
      @adapters = adapters
      @templates = templates
      @clock = clock
      @sender = sender
      @log = []
    end

    def self.install(db)
      db.run(
        "CREATE TABLE IF NOT EXISTS #{DELIVERIES_TABLE} (" \
        "key TEXT PRIMARY KEY, " \
        "state TEXT NOT NULL, " \
        "provider_id TEXT NOT NULL DEFAULT '', " \
        "last_outcome TEXT NOT NULL DEFAULT '', " \
        "attempts INTEGER NOT NULL DEFAULT 0, " \
        "updated_at INTEGER NOT NULL)"
      )
      nil
    end

    def perform(job)
      key = job.key
      return mark_already_accepted(key) if delivered?(key)

      event = decode_event(job)
      return suppress(key) unless @resolver.resolve(event.channel, event.recipient)

      message = render_for_delivery(key, event)
      adapter = require_adapter(key, event.channel)
      outcome = adapter.deliver(message)
      @log << SpinNotify.log_line(message, outcome)
      apply_outcome(key, outcome)
    end

    def delivered?(key) = 1.eql?(@db.single_value("SELECT 1 FROM #{DELIVERIES_TABLE} WHERE key = ? AND state = 'accepted'", [key]))

    private

    def mark_already_accepted(key)
      @log << "spin_notify #{key} already accepted"
      nil
    end

    def decode_event(job)
      SpinNotify.load_event(job.payload)
    rescue Invalid
      raise SpinJobs::Permanent, "unreadable payload"
    end

    def suppress(key)
      record(key, "suppressed", "", "suppressed")
      @log << "spin_notify #{key} suppressed"
      nil
    end

    def render_for_delivery(key, event)
      keyed = Event.new(key, event.channel, event.recipient, event.template, event.locale, event.payload, version: event.version)
      SpinNotify.render(keyed, @resolver, @templates, sender: @sender)
    rescue Invalid
      record(key, "invalid", "", "permanent invalid")
      raise SpinJobs::Permanent, "invalid event"
    end

    def require_adapter(key, channel)
      adapter = @adapters[channel]
      return adapter unless adapter.nil?

      record(key, "rejected", "", "permanent no_adapter")
      raise SpinJobs::Permanent, "no adapter for #{channel}"
    end

    def apply_outcome(key, outcome)
      detail = outcome.to_s
      case outcome.kind
      when "accepted"
        record(key, "accepted", outcome.provider_id, detail)
      when "transient"
        record(key, "retrying", "", detail)
        raise SpinJobs::RetryLater.new(detail, outcome.retry_after * 1000)
      when "uncertain"
        apply_uncertain(key, outcome, detail)
      else
        record(key, "rejected", "", detail)
        raise SpinJobs::Permanent, detail
      end
    end

    def apply_uncertain(key, outcome, detail)
      if outcome.retry_safe
        record(key, "retrying", "", detail)
        raise SpinJobs::RetryLater.new(detail, outcome.retry_after * 1000)
      end
      reconcile = "#{detail}: reconcile"
      record(key, "uncertain", "", reconcile)
      raise SpinJobs::Permanent, reconcile
    end

    def record(key, state, provider_id, last_outcome)
      @db.write(
        "INSERT INTO #{DELIVERIES_TABLE} (key, state, provider_id, last_outcome, attempts, updated_at) " \
        "VALUES (?, ?, ?, ?, 1, ?) " \
        "ON CONFLICT (key) DO UPDATE SET state = excluded.state, provider_id = excluded.provider_id, " \
        "last_outcome = excluded.last_outcome, attempts = attempts + 1, updated_at = excluded.updated_at",
        [key, state, provider_id, last_outcome, @clock.now_ms]
      )
      nil
    end
  end

  # Operator commands, as lines to print: list and inspect failed notification jobs
  # and retry, dismiss or prune them. Prints job ids, delivery keys, states and outcome
  # words; never an address, a name, a token or message text.
  module Ops
    USAGE = "usage: counts | failed | show ID | retry ID | dismiss ID [NOTE] | prune [DAYS]"

    def self.run(queue, db, args)
      command = Validation.as_string(args.empty? ? nil : args[0]) || ""
      run_read(command, queue, db, args) || run_write(command, queue, db, args) || [USAGE]
    end

    def self.run_read(command, queue, db, args)
      case command
      when "counts" then run_counts(queue)
      when "failed" then run_failed(queue, db)
      when "show" then run_show(queue, db, arg_id(args))
      end
    end

    def self.run_write(command, queue, db, args)
      case command
      when "retry" then run_retry(queue, arg_id(args))
      when "dismiss" then run_dismiss(queue, arg_id(args), arg_note(args))
      when "prune" then run_prune(queue, db, arg_days(args))
      end
    end

    def self.arg_id(args) = Validation.parse_uint(args.length > 1 ? args[1] : nil, 0)

    def self.arg_note(args) = Validation.as_string(args.length > 2 ? args[2] : nil) || "dismissed by operator"

    def self.arg_days(args) = Validation.parse_uint(args.length > 1 ? args[1] : nil, 30)

    def self.run_counts(queue)
      counts = queue.counts
      ["pending #{counts["pending"]} running #{counts["running"]} done #{counts["done"]} failed #{counts["failed"]}"]
    end

    def self.run_failed(queue, db)
      lines = queue.list("failed").map { |info| line(info, db) }
      lines.empty? ? ["no failed notifications"] : lines
    end

    def self.run_show(queue, db, id)
      info = queue.info(id)
      return ["no job #{id}"] if info.nil?

      state = db.single_value("SELECT state FROM #{DELIVERIES_TABLE} WHERE key = ?", [info.key])
      [line(info, db), "  delivery: #{nil.equal?(state) ? "none" : state}", "  payload: #{info.payload}"]
    end

    def self.run_retry(queue, id) = [queue.retry_failed(id) ? "job #{id} queued again" : "job #{id} is not failed"]
    def self.run_dismiss(queue, id, note) = [queue.dismiss(id, note) ? "job #{id} dismissed" : "job #{id} is not failed"]

    def self.run_prune(queue, db, days)
      now_ms = Validation.parse_uint_str(String(queue.clock.now_ms), 0)
      cutoff = now_ms - (days * DAY_MS)
      jobs = queue.prune_done(days * DAY_MS)
      rows = db.write("DELETE FROM #{DELIVERIES_TABLE} WHERE updated_at < ? AND state <> 'uncertain'", [cutoff])
      ["pruned #{jobs} done jobs and #{rows} delivery rows older than #{days} days"]
    end

    def self.line(info, db)
      outcome = db.single_value("SELECT last_outcome FROM #{DELIVERIES_TABLE} WHERE key = ?", [info.key]).to_s
      detail = outcome.empty? ? info.last_error.to_s : outcome
      "#{info.id} #{info.key} #{info.state} attempts=#{info.attempts}/#{info.max_attempts} #{detail}"
    end
  end
end
