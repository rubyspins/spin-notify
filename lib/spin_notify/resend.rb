# strict: true

# Transactional email through Resend's HTTPS API: POST https://api.resend.com/emails.
#
# Sends the notice's key as Idempotency-Key (kept by Resend for 24 hours), so retrying an
# uncertain answer within that window does not send a second email.
require "json"
require_relative "../spin_notify"
require_relative "http"

module SpinNotify
  class ResendAdapter
    API = "https://api.resend.com"
    TRY_AGAIN = [408, 429].freeze
    # Resend error names that mean "do not retry as is".
    PERMANENT = %w[
      validation_error missing_required_field missing_required_parameter
      invalid_parameter invalid_from_address missing_api_key
      restricted_api_key suspended_api_key invalid_api_key
      invalid_permission invalid_idempotency_key invalid_idempotent_request
      not_found method_not_allowed
    ].freeze

    def initialize(api_key, transport, sender:, api: API)
      @api_key = Validation.secret!("Resend API key", api_key)
      @transport = transport
      @sender = SpinNotify.sender!(sender)
      @api = api
    end

    def request_for(notice)
      fields = {
        "from" => @sender,
        "to" => [SpinNotify.address!("to", notice.to)],
        "subject" => notice.subject,
        "text" => notice.text,
        "html" => notice.html
      }
      headers = {
        "Content-Type" => "application/json",
        "Authorization" => "Bearer #{@api_key}",
        "Idempotency-Key" => notice.key
      }
      HTTPRequest.new("#{@api}/emails", headers, JSON.generate(fields))
    end

    def deliver(notice)
      ResendAdapter.classify(@transport.post(request_for(notice)))
    rescue TransportError => e
      # With the idempotency key a retry within 24 hours is safe either way.
      Outcome.new(e.sent ? "uncertain" : "transient", e.sent ? "timeout_after_send" : "not_sent", retry_safe: true)
    end

    def self.classify(response)
      data = SpinNotify.parse_json_object(response.body)
      status = response.status
      return classify_success(data, status) if status >= 200 && status < 300

      classify_failure(data, response, status)
    end

    def self.classify_success(data, status)
      id = Validation.as_string(nil.equal?(data) ? nil : data["id"])
      return Outcome.new("uncertain", "no_message_id", status:, retry_safe: true) if id.nil? || id.empty?

      Outcome.new("accepted", "sent", status:, provider_id: id)
    end

    def self.classify_failure(data, response, status)
      raw_name = Validation.as_string(nil.equal?(data) ? nil : data["name"])
      name = raw_name.nil? ? "http_#{status}" : raw_name
      retry_after = retry_seconds(response)
      return Outcome.new("transient", name, status:, retry_after:, retry_safe: true) if TRY_AGAIN.include?(status)
      return Outcome.new("transient", name, status:, retry_after: 1, retry_safe: true) if name == "concurrent_idempotent_requests"
      return Outcome.new("uncertain", name, status:, retry_after:, retry_safe: true) if status >= 500
      return Outcome.new("permanent", name, status:) if PERMANENT.include?(name) || status < 500

      Outcome.new("uncertain", name, status:, retry_safe: true)
    end

    def self.retry_seconds(response)
      after = seconds(response.header("retry-after"))
      after.zero? ? seconds(response.header("ratelimit-reset")) : after
    end

    def self.seconds(value) = Validation.parse_uint(value, 0)
  end
end
