# frozen_string_literal: true

# Direct notifications without spin-jobs or spin-off: app-supplied templates,
# explicit sender, and RecordingAdapter preview.
require "spin_notify"

class BookingTemplates
  def subject(event)
    case event.template
    when "booking_confirmation" then "Booking confirmed: #{event.field("date")}"
    else raise SpinNotify::Invalid, "unknown template #{event.template}"
    end
  end

  def lines(event)
    case event.template
    when "booking_confirmation"
      ["Hello #{event.field("guest")},", "your booking for #{event.field("seats")} on #{event.field("date")} is confirmed."]
    else
      raise SpinNotify::Invalid, "unknown template #{event.template}"
    end
  end
end

resolver = SpinNotify::FixtureResolver.new({
  "email:guest:7" => "ada@example.test",
  "telegram:guest:7" => "4242"
})
recorder = SpinNotify::RecordingAdapter.new
notifier = SpinNotify::Notifier.new(
  resolver,
  { "email" => recorder, "telegram" => recorder },
  BookingTemplates.new,
  sender: "Workshop <bookings@example.test>"
)

event = SpinNotify::Event.new(
  "evt-booking-42",
  "email",
  "guest:7",
  "booking_confirmation",
  "en",
  { "guest" => "Ada", "date" => "2026-12-24", "seats" => "2" }
)
notifier.deliver(event)
notifier.log.each { |line| puts line }
