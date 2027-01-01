# strict: true

module SpinNotify
  # The event can't be sent as it is, and never will be.
  class Invalid < StandardError; end

  # The app has no address for this recipient on this channel, or the person opted out.
  class NoDestination < Invalid; end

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

  # A rendered event: what an adapter's #deliver gets. to is the address on that channel.
  # Send key along when the provider refuses duplicates.
  class Notice
    attr_reader :key, :channel, :to, :subject, :lines, :locale

    def initialize(key:, channel:, to:, subject:, lines:, locale:)
      @key = key
      @channel = channel
      @to = to
      @subject = subject
      @lines = lines
      @locale = locale
    end

    def text = "#{@subject}\n\n#{@lines.join("\n")}\n"

    def html
      paragraphs = @lines.map { |line| "<p>#{SpinNotify.escape_html(line)}</p>" }
      "<p><strong>#{SpinNotify.escape_html(@subject)}</strong></p>\n#{paragraphs.join("\n")}"
    end
  end

  # For tests and previews: addresses from a Hash, under "channel:recipient".
  class FixtureResolver
    def initialize(entries) = @entries = entries

    def resolve(channel, recipient) = @entries["#{channel}:#{recipient}"]
  end

  # What a delivery came to. kind is one of:
  #   accepted   the provider took the message (provider_id when it gave one)
  #   permanent  it will not be accepted as it is: do not retry
  #   transient  not sent; retry, after retry_after seconds when the provider said so
  #   uncertain  it may have been sent (timeout after submission, a 5xx, an unreadable
  #              answer): retrying can send twice unless retry_safe (the provider
  #              deduplicates on the key)
  # Nothing here holds an address, a token or message text, so an Outcome can be logged.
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

    # For an HTTP status that isn't a success, 0 for no answer, from a provider that refuses duplicates.
    def self.for_status(status)
      return new("transient", "http_#{status}", status:, retry_safe: true) if [408, 429].include?(status)
      return new("permanent", "http_#{status}", status:) if status >= 400 && status < 500

      new("uncertain", status.zero? ? "no_answer" : "http_#{status}", status:, retry_safe: true)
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
