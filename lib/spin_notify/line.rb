# strict: true

# LINE, with the spin-line gem: a push message from a bot, to a user, group or room id.
require "digest"
require "spin_line"
require_relative "../spin_notify"

module SpinNotify
  # client is a SpinLine::Client. LINE sends a message with the same retry key once in 24 hours,
  # so a retry within that time is safe. Every push counts towards the monthly quota.
  class LineAdapter
    MAX_TEXT_LENGTH = 5000
    MONTHLY_LIMIT = "monthly limit"

    def initialize(client) = @client = client

    def deliver(notice)
      text = notice.text.strip
      return Outcome.new("permanent", "text_too_long") if Validation.utf16_length(text) > MAX_TEXT_LENGTH

      @client.push(notice.to, text, retry_key: LineAdapter.retry_key(notice.key)) # strict: allow a SpinLine::Client
      Outcome.new("accepted", "sent")
    rescue SpinLine::Client::Error => e
      # Also a 429, but no retry helps before next month.
      status = Validation.as_uint(e.status, 0)
      return Outcome.new("permanent", "monthly_limit", status:) if status == 429 && String(e.reason).include?(MONTHLY_LIMIT)

      Outcome.for_status(status)
    end

    # LINE wants a UUID: the same one for the same key.
    def self.retry_key(key)
      hex = Digest::SHA256.hexdigest(key)
      [hex[0, 8], hex[8, 4], hex[12, 4], hex[16, 4], hex[20, 12]].join("-")
    end
  end
end
