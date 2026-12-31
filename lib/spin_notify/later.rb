# strict: true

# Durable delivery: Outbox#deliver_later writes the notification as a SpinJobs job in
# the caller's transaction; a worker process delivers it after commit through the same
# adapters Notifier uses at once. The app's own SQLite or PostgreSQL database, no second queue.
require "json"
require "spin_jobs"
require "spinoff"
require_relative "../spin_notify"
require_relative "json_util"

module SpinNotify
  DELIVERIES_TABLE = :spin_notify_deliveries
  DAY_MS = 86_400_000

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
      @queue.enqueue(
        SpinNotify.delivery_key(event),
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
  # after a crash can tell an accepted delivery from a new one. The block, if any, gets one
  # log line per job.
  class DeliveryHandler
    def self.install(db)
      db.create_table?(DELIVERIES_TABLE) do |t|
        t.string :key, primary_key: true
        t.string :state, null: false
        t.string :provider_id, null: false, default: ""
        t.string :last_outcome, null: false, default: ""
        t.integer :attempts, null: false, default: 0
        t.integer :updated_at, null: false
      end
      nil
    end

    def initialize(db, resolver, adapters, templates, clock: SpinJobs::SystemClock.new, &on_log)
      @db = db
      @resolver = resolver
      @adapters = adapters
      @templates = templates
      @clock = clock
      @on_log = on_log
    end

    def perform(job)
      key = job.key
      return log("#{key} already accepted") if delivered?(key)

      event = decode_event(job)
      adapter = require_adapter(key, event.channel)
      outcome = adapter.deliver(SpinNotify.render(event, @resolver, @templates))
      log(SpinNotify.log_line(key, outcome))
      apply_outcome(key, outcome)
    rescue NoDestination
      record(key, "suppressed", "", "suppressed")
      log("#{key} suppressed")
    rescue Invalid => e
      record(key, "invalid", "", "permanent invalid")
      log("#{key} permanent invalid (#{e.message})")
      raise SpinJobs::Permanent, "invalid event"
    end

    def delivered?(key) = @db[DELIVERIES_TABLE].where(key:, state: "accepted").any?

    private

    def log(line)
      @on_log&.call(line)
      nil
    end

    def decode_event(job)
      SpinNotify.load_event(job.payload)
    rescue Invalid
      raise SpinJobs::Permanent, "unreadable payload"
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
      @db[DELIVERIES_TABLE]
        .insert_conflict(target: [:key], update: {
          state: Spinoff.excluded(:state), provider_id: Spinoff.excluded(:provider_id),
          last_outcome: Spinoff.excluded(:last_outcome), updated_at: Spinoff.excluded(:updated_at),
          attempts: Spinoff[Spinoff.qualify(DELIVERIES_TABLE, :attempts)] + 1
        })
        .insert(key:, state:, provider_id:, last_outcome:, attempts: 1, updated_at: @clock.now_ms)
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
      when "prune"
        days = arg_days(args)
        days.negative? ? nil : run_prune(queue, db, days)
      end
    end

    def self.arg_id(args) = Validation.parse_uint(args.length > 1 ? args[1] : nil, 0)

    def self.arg_note(args) = Validation.as_string(args.length > 2 ? args[2] : nil) || "dismissed by operator"

    # -1 for anything but a number, so that a typo deletes nothing.
    def self.arg_days(args) = args.length > 1 ? Validation.parse_uint(args[1], -1) : 30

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

      state = db[DELIVERIES_TABLE].where(key: info.key).get(:state)
      [line(info, db), "  delivery: #{nil.equal?(state) ? "none" : state}", "  payload: #{info.payload}"]
    end

    def self.run_retry(queue, id) = [queue.retry_failed(id) ? "job #{id} queued again" : "job #{id} is not failed"]
    def self.run_dismiss(queue, id, note) = [queue.dismiss(id, note) ? "job #{id} dismissed" : "job #{id} is not failed"]

    def self.run_prune(queue, db, days)
      now_ms = Validation.parse_uint_str(String(queue.clock.now_ms), 0)
      cutoff = now_ms - (days * DAY_MS)
      jobs = queue.prune_done(days * DAY_MS)
      rows = db[DELIVERIES_TABLE].where(updated_at: ...cutoff).exclude(state: "uncertain").delete
      ["pruned #{jobs} done jobs and #{rows} delivery rows older than #{days} days"]
    end

    def self.line(info, db)
      outcome = db[DELIVERIES_TABLE].where(key: info.key).get(:last_outcome).to_s
      detail = outcome.empty? ? info.last_error.to_s : outcome
      "#{info.id} #{info.key} #{info.state} attempts=#{info.attempts}/#{info.max_attempts} #{detail}"
    end
  end
end
