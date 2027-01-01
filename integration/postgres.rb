# Queued delivery on PostgreSQL: postgres.rb URL, of an empty database. Identical output on CRuby and Spinel.
require "spinoff"
require "spinoff/postgres"
require "spin_jobs"
require "spin_notify"
require "spin_notify/later"

class Templates
  def subject(event) = "Booked #{event.field("date")}"
  def lines(_event) = ["See you there."]
end

# Refuses once, then accepts.
class Flaky
  def initialize = @calls = 0

  def deliver(notice)
    @calls += 1
    return SpinNotify::Outcome.new("transient", "busy", retry_after: 5) if @calls == 1

    SpinNotify::Outcome.new("accepted", "sent", provider_id: "#{notice.to}-#{@calls}")
  end
end

db = Spinoff.postgres(ARGV.fetch(0))
clock = SpinJobs::ManualClock.new(1_800_000_000_000)
SpinJobs.install(db)
2.times { SpinNotify::DeliveryHandler.install(db) }
queue = SpinJobs::Queue.new(db, clock)
event = SpinNotify::Event.new("booking-1", "chat", "guest:7", "booking", "en", { "date" => "24 May" })
outbox = SpinNotify::Outbox.new(queue)
puts "queued: #{!outbox.deliver_later(event).nil?}, again: #{outbox.deliver_later(event).inspect}"

resolver = SpinNotify::FixtureResolver.new({ "chat:guest:7" => "room" })
handler = SpinNotify::DeliveryHandler.new(db, resolver, { "chat" => Flaky.new }, Templates.new, clock:) { |line| puts line }
worker = SpinJobs::Worker.new(queue, SpinJobs::Registry.new.register(SpinNotify::HANDLER, handler), lease_ms: 60_000)
puts worker.work_once
clock.advance(5_000)
puts worker.work_once
db[SpinNotify::DELIVERIES_TABLE].select(:state, :provider_id, :attempts, :updated_at).each do |row|
  puts "#{row["state"]} #{row["provider_id"]} attempts=#{row["attempts"]} at=#{row["updated_at"]}"
end
clock.advance(31 * SpinNotify::DAY_MS)
puts SpinNotify::Ops.run(queue, db, ["prune"])
db.close
