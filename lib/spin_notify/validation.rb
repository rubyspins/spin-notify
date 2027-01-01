# strict: true

module SpinNotify
  # Pure byte-level validation and HTML escaping (no regexes, zero ReDoS risk).
  module Validation
    FORBIDDEN_ADDRESS_BYTES = [
      34, 40, 41, 44, 59, 60, 62, 64, 91, 92, 93 # " ( ) , ; < > @ [ \ ]
    ].freeze

    def self.escape_html(text) = text.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;").gsub("\"", "&quot;")

    def self.header!(name, value)
      raise Invalid, "#{name} is required" if value.nil?
      raise Invalid, "#{name} contains a line break" if line_break?(value)
      raise Invalid, "#{name} is empty" if value.strip.empty?

      value
    end

    def self.address!(name, value)
      raise Invalid, "#{name} is not an email address" unless valid_address?(value)

      value
    end

    def self.sender!(value)
      header!("from", value)
      open_idx = value.index("<")
      if !open_idx.nil? && value.end_with?(">")
        address!("from", value[(open_idx + 1)...-1])
        display = value[0...open_idx].strip
        raise Invalid, "from name contains a quote" if display.include?("\"")
      else
        address!("from", value)
      end
      value
    end

    # A key or token usually gets its stray line break from a file. In a URL or header it would
    # be in the error message, so it is refused here, without showing it.
    def self.secret!(name, value)
      raise ArgumentError, "#{name} is empty" if value.to_s.empty?
      raise ArgumentError, "#{name} has a space, line break or non-ASCII character" unless count_bytes(value, 33, 126) == value.bytesize

      value
    end

    # Printable ASCII without "/": other bytes, and "%" itself, become %XX.
    def self.escape_key(text)
      out = +""
      text.each_byte do |byte|
        plain = byte > 32 && byte < 127 && byte != 37 && byte != 47
        out << (plain ? byte.chr : format("%%%02X", byte))
      end
      out
    end

    def self.line_break?(value)
      i = 0
      len = value.bytesize
      while i < len
        byte = value.getbyte(i)
        return true if byte == 10 || byte == 13

        i += 1
      end
      false
    end

    def self.valid_address?(value)
      return false unless value.is_a?(String)

      at = value.index("@")
      return false if at.nil? || at.zero? || value.index("@", at + 1)

      local = value[0...at]
      domain = value[(at + 1)..]
      return false if domain.nil? || domain.empty?

      valid_token?(local) && valid_domain?(domain)
    end

    def self.valid_token?(part)
      i = 0
      len = part.bytesize
      return false if len.zero?

      while i < len
        byte = part.getbyte(i)
        return false if byte <= 32 || byte == 127 || FORBIDDEN_ADDRESS_BYTES.include?(byte)

        i += 1
      end
      true
    end

    def self.valid_domain?(domain)
      return false unless valid_token?(domain)
      return false if domain.start_with?(".") || domain.end_with?(".") || domain.include?("..")

      dot = domain.rindex(".")
      !dot.nil? && valid_tld?(domain[(dot + 1)..].to_s)
    end

    # xn-- starts one in another alphabet, such as .рф.
    def self.valid_tld?(tld) = tld.bytesize >= 2 && (tld.start_with?("xn--") || ascii_letters?(tld))

    def self.ascii_letters?(value)
      i = 0
      len = value.bytesize
      while i < len
        byte = value.getbyte(i)
        letter = (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
        return false unless letter

        i += 1
      end
      true
    end

    def self.count_bytes(text, first, last)
      count = 0
      i = 0
      while i < text.bytesize
        byte = text.getbyte(i)
        count += 1 if byte >= first && byte <= last
        i += 1
      end
      count
    end

    # As Telegram, LINE and Discord count: most emoji are 2. In UTF-8 those start with a byte from 0xF0.
    def self.utf16_length(text) = text.length + count_bytes(text, 0xF0, 0xF7)

    # An address may be a number, such as a chat id.
    def self.string_or_empty(value) = nil.equal?(value) ? "" : String(value)

    # What an app's template returned, as an Array of nothing but Strings.
    def self.strings(list)
      out = []
      i = 0
      while i < list.length
        out << String(list[i])
        i += 1
      end
      out
    end

    def self.parse_uint(value, fallback)
      str = as_string(value)
      return fallback if str.nil?

      parse_uint_str(str, fallback)
    end

    def self.as_string(value)
      case value
      when String then String(value)
      end
    end

    def self.as_uint(value, fallback)
      case value
      when Integer then parse_uint_str(String(value), fallback)
      else fallback
      end
    end

    def self.whole_seconds(value) = Float(String(value)).ceil

    def self.hash?(value)
      case value
      when Hash then true
      else false
      end
    end

    def self.parse_uint_str(str, fallback)
      len = str.bytesize
      return fallback if len.zero?

      acc = 0
      i = 0
      while i < len
        byte = str.getbyte(i)
        return fallback if byte < 48 || byte > 57

        acc = (acc * 10) + (byte - 48)
        i += 1
      end
      acc
    end
  end

  def self.escape_html(text) = Validation.escape_html(text)
  def self.header!(name, value) = Validation.header!(name, value)
  def self.address!(name, value) = Validation.address!(name, value)
  def self.sender!(value) = Validation.sender!(value)
end
