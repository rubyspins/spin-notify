# strict: true

# SpinNotify: render one event for Telegram or email and deliver it synchronously
# through an adapter. No network, no credentials, no queue in this file; provider
# adapters live in spin_notify/telegram.rb and spin_notify/resend.rb, and durable
# queued delivery lives in spin_notify/later.rb.
require_relative "spin_notify/version"
require_relative "spin_notify/messages"
require_relative "spin_notify/validation"
require_relative "spin_notify/notifier"

module SpinNotify
  EVENT_VERSION = 1
  CHANNELS = %w[telegram email].freeze

  # The one log line a delivery may write: event, channel and outcome. No recipient,
  # no text, no token.
  def self.log_line(message, outcome) = "spin_notify #{message.event_id} #{message.channel} #{outcome}"

  # Renders event for its channel using app-supplied templates (an object with
  # #subject(event) -> String and #lines(event) -> Array[String]).
  # Raises Invalid for a missing field, an unknown template or channel, an unresolvable
  # recipient, a missing email sender, or an unsafe header.
  def self.render(event, resolver, templates, sender: nil)
    raise Invalid, "event version #{event.version} is not #{EVENT_VERSION}" if event.version != EVENT_VERSION
    raise Invalid, "unknown channel #{event.channel}" unless CHANNELS.include?(event.channel)

    target = resolver.resolve(event.channel, event.recipient)
    raise Invalid, "no #{event.channel} destination for #{event.recipient}" unless target

    subject = templates.subject(event)
    lines = templates.lines(event)
    return render_telegram(event.id, target, subject, lines) if event.channel == "telegram"

    render_email(event.id, sender, target, subject, lines)
  end

  def self.render_telegram(event_id, chat_id, subject, lines)
    escaped_lines = lines.map { |line| escape_html(line) }
    text = "<b>#{escape_html(subject)}</b>\n#{escaped_lines.join("\n")}"
    TelegramMessage.new(event_id, chat_id, text)
  end

  def self.render_email(event_id, sender, target, subject, lines)
    html_lines = lines.map { |line| "<p>#{escape_html(line)}</p>" }
    html = "<p><strong>#{escape_html(subject)}</strong></p>\n#{html_lines.join("\n")}"
    plain = "#{subject}\n\n#{lines.join("\n")}\n"
    EmailMessage.new(event_id, sender!(sender), address!("to", target), header!("subject", subject), plain, html)
  end
end
