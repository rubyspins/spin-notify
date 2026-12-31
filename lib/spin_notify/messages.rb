# strict: true

module SpinNotify
  class Invalid < StandardError; end

  # One notification to send, as plain data. version lets a stored event outlive a
  # change to this shape.
  class Event
    attr_reader :version, :id, :channel, :recipient, :template, :locale, :payload

    def initialize(id, channel, recipient, template, locale, payload, version: EVENT_VERSION)
      @id = id
      @channel = channel
      @recipient = recipient
      @template = template
      @locale = locale
      @payload = payload
      @version = version
    end

    def field(name)
      value = @payload[name]
      raise Invalid, "#{@template} needs #{name}" if nil.equal?(value)

      text = String(value)
      raise Invalid, "#{@template} needs #{name}" if text.strip.empty?

      text
    end
  end

  # Where a recipient reference goes on a channel, or nil when the app will not send
  # there (no address, opted out). The app implements this; FixtureResolver is a fake.
  class FixtureResolver
    def initialize(entries) = @entries = entries

    def resolve(channel, recipient) = @entries["#{channel}:#{recipient}"]
  end

  class FixtureClock
    def initialize(iso) = @iso = iso

    def iso8601 = @iso
  end

  class TelegramMessage
    attr_reader :event_id, :chat_id, :text

    def initialize(event_id, chat_id, text)
      @event_id = event_id
      @chat_id = chat_id
      @text = text
    end

    def channel = "telegram"
  end

  class EmailMessage
    attr_reader :event_id, :from, :to, :subject, :text, :html

    def initialize(event_id, from, to, subject, text, html)
      @event_id = event_id
      @from = from
      @to = to
      @subject = subject
      @text = text
      @html = html
    end

    def channel = "email"
  end

  # What a delivery came to. kind is one of:
  #   accepted   the provider took the message (provider_id when it gave one)
  #   permanent  it will not be accepted as it is: do not retry
  #   transient  not sent; retry, after retry_after seconds when the provider said so
  #   uncertain  it may have been sent (timeout after submission, a 5xx, an unreadable
  #              answer): retrying can send twice unless retry_safe (the provider
  #              deduplicates on the event id)
  # Nothing here holds a recipient, a token or message text, so an Outcome can be logged.
  class Outcome
    attr_reader :kind, :code, :status, :provider_id, :retry_after, :retry_safe

    def initialize(kind, code, status: 0, provider_id: "", retry_after: 0, retry_safe: false)
      @kind = kind
      @code = code
      @status = status
      @provider_id = provider_id
      @retry_after = retry_after
      @retry_safe = retry_safe
    end

    def accepted? = @kind == "accepted"

    def to_s
      line = "#{@kind} #{@code}"
      line << " status=#{@status}" if @status.positive?
      line << " id=#{@provider_id}" unless @provider_id.empty?
      line << " retry_after=#{@retry_after}" if @retry_after.positive?
      line << " retry_safe" if @retry_safe
      line.freeze
    end
  end
end
