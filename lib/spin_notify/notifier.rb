# strict: true

module SpinNotify
  # An adapter that delivers nowhere: it keeps each notice and accepts it. For
  # previews in development and for tests.
  class RecordingAdapter
    attr_reader :notices

    def initialize = @notices = []

    def deliver(notice)
      @notices << notice
      Outcome.new("accepted", "recorded", provider_id: "rec-#{@notices.length}")
    end
  end

  # Renders and delivers one event at once. adapters is a Hash from channel to an object with
  # #deliver(notice) that returns an Outcome. The block, if any, gets one log line per event.
  class Notifier
    def initialize(resolver, adapters, templates, &on_log)
      @resolver = resolver
      @adapters = adapters
      @templates = templates
      @on_log = on_log
    end

    def deliver(event)
      adapter = @adapters[event.channel]
      return finish(event, Outcome.new("permanent", "no_adapter"), "") if adapter.nil?

      finish(event, adapter.deliver(SpinNotify.render(event, @resolver, @templates)), "")
    rescue NoDestination
      finish(event, Outcome.new("permanent", "no_destination"), "")
    rescue Invalid => e
      finish(event, Outcome.new("permanent", "invalid"), " (#{e.message})")
    end

    private

    def finish(event, outcome, reason)
      @on_log&.call("#{SpinNotify.log_line("#{event.id} #{event.channel}", outcome)}#{reason}")
      outcome
    end
  end
end
