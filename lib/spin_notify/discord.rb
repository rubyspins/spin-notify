# strict: true

# Discord, with the spin-cord gem: a message from a bot.
require "digest"
require "spin_cord"
require_relative "../spin_notify"

module SpinNotify
  # client is a SpinCord::Client. The address is a channel id, or "user:" and a user id for a direct message.
  # Discord posts a message with the same nonce once in a few minutes: a retry later than that can post it twice.
  class DiscordAdapter
    MAX_TEXT_LENGTH = 2000
    NONCE_LENGTH = 25
    SUPPRESS_EMBEDS = 4
    DIRECT = "user:"
    MARKUP = "\\*_~`|>#[]()<"

    def initialize(client) = @client = client

    def deliver(notice)
      content = DiscordAdapter.content(notice)
      return Outcome.new("permanent", "text_too_long") if Validation.utf16_length(content) > MAX_TEXT_LENGTH

      post(channel_for(notice.to), content, Digest::SHA256.hexdigest(notice.key)[0, NONCE_LENGTH].to_s)
    rescue SpinCord::Client::RateLimited => e
      Outcome.new("transient", "too_many_requests", status: 429, retry_after: Validation.whole_seconds(e.retry_after), retry_safe: true)
    rescue SpinCord::Client::Unreachable => e
      Outcome.new("permanent", "unreachable", status: Validation.as_uint(e.status, 0))
    rescue SpinCord::Client::Error => e
      Outcome.for_status(Validation.as_uint(e.status, 0))
    end

    def self.content(notice)
      lines = notice.lines.map { |line| escape(line) }
      "**#{escape(notice.subject)}**\n#{lines.join("\n")}"
    end

    # Data may not format the message or hide a link behind other words. A bare address stays as it is.
    def self.escape(text)
      words = text.split(/ /, -1).map { |word| word.start_with?("https://", "http://") ? word : escape_word(word) }
      words.join(" ")
    end

    def self.escape_word(word)
      out = +""
      word.each_char do |char|
        out << "\\" if MARKUP.include?(char)
        out << char
      end
      out
    end

    private

    def channel_for(address)
      return address unless address.start_with?(DIRECT)

      direct = @client.call("POST", "/users/@me/channels", { "recipient_id" => address.delete_prefix(DIRECT) }) # strict: allow a SpinCord::Client
      Validation.string_or_empty(direct["id"]) # strict: allow Discord's JSON
    end

    def post(channel, content, nonce)
      answer = @client.call("POST", "/channels/#{channel}/messages", { # strict: allow a SpinCord::Client
        "content" => content, "nonce" => nonce, "enforce_nonce" => true,
        "flags" => SUPPRESS_EMBEDS, "allowed_mentions" => { "parse" => [] }
      })
      Outcome.new("accepted", "sent", provider_id: Validation.string_or_empty(answer["id"])) # strict: allow Discord's JSON
    end
  end
end
