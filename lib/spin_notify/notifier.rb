# strict: true

module SpinNotify
  # An adapter that delivers nowhere: it keeps each message and accepts it. For
  # previews in development and for tests.
  class RecordingAdapter
    attr_reader :messages

    def initialize = @messages = []

    def deliver(message)
      @messages << message
      Outcome.new("accepted", "recorded", provider_id: "rec-#{@messages.length}")
    end
  end

  # Renders and delivers one event, synchronously, and logs one line. An event that
  # cannot be rendered is a permanent outcome and reaches no adapter.
  class Notifier
    attr_reader :log

    def initialize(resolver, adapters, templates, sender: nil)
      @resolver = resolver
      @adapters = adapters
      @templates = templates
      @sender = sender
      @log = []
    end

    def deliver(event)
      message = render_event(event)
      return Outcome.new("permanent", "invalid") if message.nil?

      adapter = @adapters[event.channel]
      outcome = adapter.nil? ? Outcome.new("permanent", "no_adapter") : adapter.deliver(message)
      @log << SpinNotify.log_line(message, outcome)
      outcome
    end

    private

    def render_event(event)
      SpinNotify.render(event, @resolver, @templates, sender: @sender)
    rescue Invalid => e
      reason = Validation.strip_recipient(e.message)
      @log << "spin_notify #{event.id} #{event.channel} permanent invalid (#{reason})"
      nil
    end
  end
end
