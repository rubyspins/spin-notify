# strict: true

require "json"

module SpinNotify
  # Parses a JSON object, or returns nil when the body is not a valid JSON object.
  def self.parse_json_object(body)
    data = JSON.parse(body)
    case data
    when Hash then data
    end
  rescue JSON::ParserError
    nil
  end
end
