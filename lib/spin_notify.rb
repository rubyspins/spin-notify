# strict: true

# SpinNotify: render one event once and deliver it through the adapter of its channel.
# This file knows no channel, network, credentials or queue. The adapters that come with
# the gem are in spin_notify/mail.rb, resend.rb, line.rb, discord.rb and telegram.rb; queued
# delivery is in spin_notify/later.rb.
require_relative "spin_notify/version"
require_relative "spin_notify/validation"
require_relative "spin_notify/messages"
require_relative "spin_notify/notifier"

module SpinNotify
  EVENT_VERSION = 1
  HANDLER = "spin_notify"
  MAX_KEY_LENGTH = 256

  # Names one delivery: this event, to this recipient, on this channel. A queue keeps one job
  # per key and a provider that refuses duplicates gets it too. Printable ASCII, for a header;
  # the escapes keep "a/b" to "c" apart from "a" to "b/c".
  def self.delivery_key(event)
    raise Invalid, "event id is empty" if event.id.strip.empty?
    raise Invalid, "recipient is empty" if event.recipient.strip.empty?
    raise Invalid, "channel is empty" if event.channel.strip.empty?

    parts = [event.id, event.recipient, event.channel].map { |part| Validation.escape_key(part) }
    key = "#{HANDLER}/#{parts.join("/")}"
    raise Invalid, "delivery key is over #{MAX_KEY_LENGTH} characters" if key.length > MAX_KEY_LENGTH

    key
  end

  # The one log line a delivery may write. No address, no text, no token.
  def self.log_line(key, outcome) = "#{key} #{outcome}"

  # What the event says, ready for any adapter. resolver has #resolve(channel, recipient);
  # templates has #subject(event) and #lines(event). Raises NoDestination when the resolver
  # knows no address, and Invalid for anything else that can't be sent.
  def self.render(event, resolver, templates)
    raise Invalid, "event version #{event.version} is not #{EVENT_VERSION}" if event.version != EVENT_VERSION

    key = delivery_key(event)
    to = Validation.string_or_empty(resolver.resolve(event.channel, event.recipient))
    raise NoDestination, "no #{event.channel} destination" if to.strip.empty?

    subject = header!("subject", templates.subject(event))
    Notice.new(key:, channel: event.channel, to:, subject:, lines: Validation.strings(templates.lines(event)), locale: event.locale)
  end
end
