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

    def initialize(token, transport, api = API)
      raise ArgumentError, "Telegram token is empty" if token.to_s.empty?

      @token = token
      @transport = transport
      @api = api
    end

    def request_for(message)
      body = JSON.generate({
        "chat_id" => message.chat_id,
        "text" => message.text,
        "parse_mode" => "HTML",
        "link_preview_options" => { "is_disabled" => true }
      })
      HTTPRequest.new("#{@api}/bot#{@token}/sendMessage", { "Content-Type" => "application/json" }, body)
    end

    def deliver(message)
      return Outcome.new("permanent", "empty_text") if message.text.strip.empty?
      return Outcome.new("permanent", "text_too_long") if message.text.length > MAX_TEXT_LENGTH

      begin
        response = @transport.post(request_for(message))
      rescue TransportError => e
        return Outcome.new(e.sent ? "uncertain" : "transient", e.sent ? "timeout_after_send" : "not_sent")
      end
      TelegramAdapter.classify(response)
    end

    def self.classify(response)
      data = SpinNotify.parse_json_object(response.body)
      return classify_unreadable(response.status) if nil.equal?(data)
      return classify_ok(data, response.status) if true.equal?(data["ok"])

      classify_error(data, response.status)
    end

    def self.classify_unreadable(status)
      kind = status >= 400 && status < 500 ? "permanent" : "uncertain"
      Outcome.new(kind, "unreadable_answer", status:)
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
