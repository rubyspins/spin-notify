# strict: true

# Telegram Bot API sendMessage (https://core.telegram.org/bots/api#sendmessage).
#
# Telegram has no idempotency key: a message whose answer was lost (uncertain) is
# sent again if retried. Callers should surface uncertain Telegram outcomes to an
# operator rather than retrying automatically.
require "json"
require_relative "../spin_notify"
require_relative "http"

module SpinNotify
  class TelegramAdapter
    API = "https://api.telegram.org"
    MAX_TEXT_LENGTH = 4096

    def initialize(token, transport, api: API)
      @token = Validation.secret!("Telegram token", token)
      @transport = transport
      @api = api
    end

    def request_for(notice)
      lines = notice.lines.map { |line| SpinNotify.escape_html(line) }
      body = JSON.generate({
        "chat_id" => notice.to,
        "text" => "<b>#{SpinNotify.escape_html(notice.subject)}</b>\n#{lines.join("\n")}",
        "parse_mode" => "HTML",
        "link_preview_options" => { "is_disabled" => true }
      })
      HTTPRequest.new("#{@api}/bot#{@token}/sendMessage", { "Content-Type" => "application/json" }, body)
    end

    def deliver(notice)
      return Outcome.new("permanent", "text_too_long") if TelegramAdapter.length_of(notice) > MAX_TEXT_LENGTH

      TelegramAdapter.classify(@transport.post(request_for(notice)))
    rescue TransportError => e
      Outcome.new(e.sent ? "uncertain" : "transient", e.sent ? "timeout_after_send" : "not_sent")
    end

    # As Telegram counts: without the markup, in UTF-16 units, so most emoji are 2. In UTF-8
    # those characters start with a byte from 0xF0.
    def self.length_of(notice)
      text = "#{notice.subject}\n#{notice.lines.join("\n")}"
      text.length + Validation.count_bytes(text, 0xF0, 0xF7)
    end

    def self.classify(response)
      data = SpinNotify.parse_json_object(response.body)
      return classify_unreadable(response) if nil.equal?(data)
      return classify_ok(data, response.status) if true.equal?(data["ok"])

      classify_error(data, response.status)
    end

    # Not Telegram's JSON, so from a proxy on the way.
    def self.classify_unreadable(response)
      status = response.status
      wait = Validation.parse_uint(response.header("retry-after"), 0)
      return Outcome.new("transient", "too_many_requests", status:, retry_after: wait) if status == 429

      Outcome.new(status >= 400 && status < 500 ? "permanent" : "uncertain", "unreadable_answer", status:)
    end

    def self.classify_ok(data, status)
      result = data["result"]
      id = Validation.hash?(result) ? result["message_id"] : nil
      return Outcome.new("uncertain", "no_message_id", status:) if nil.equal?(id)

      Outcome.new("accepted", "sent", status:, provider_id: String(id))
    end

    def self.classify_error(data, status)
      code = Validation.as_uint(data["error_code"], status)
      params = data["parameters"]
      raw_retry = Validation.hash?(params) ? params["retry_after"] : nil
      retry_after = Validation.as_uint(raw_retry, 0)
      return Outcome.new("transient", "too_many_requests", status:, retry_after:) if code == 429
      return Outcome.new("uncertain", "server_error", status:) if code >= 500
      return Outcome.new("transient", "unknown_failure", status:) if code < 400

      Outcome.new("permanent", "rejected_#{code}", status:)
    end
  end
end
