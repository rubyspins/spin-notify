# strict: true

# The HTTP boundary the provider adapters share: a request in, a response out, or a
# TransportError that says whether the request may have reached the provider.
require "net/http"
# Literal require so a native Spinel build links TLS: Spinel's net/http speaks https
# only when the program requires openssl itself.
require "openssl"
require "uri"
require_relative "json_util"
require_relative "validation"

module SpinNotify
  class HTTPRequest
    attr_reader :url, :headers, :body

    def initialize(url, headers, body)
      @url = url
      @headers = headers
      @body = body
    end
  end

  class HTTPResponse
    attr_reader :status, :headers, :body

    # headers: lower-case names.
    def initialize(status, headers, body)
      @status = Validation.parse_uint_str(status.to_s, 0)
      @headers = headers
      @body = body
    end

    def header(name) = @headers[name]
  end

  # sent: false when the request certainly did not reach the provider (refused, DNS,
  # connect timeout, TLS handshake failure); true when it may have (a timeout or reset
  # after writing it).
  class TransportError < StandardError
    attr_reader :sent

    def initialize(message, sent)
      super(message)
      @sent = sent
    end
  end

  # Net::HTTP with bounded timeouts. One request per connection: notifications are
  # rare enough that keeping connections open is not worth their failure modes.
  class NetHTTPTransport
    def initialize(open_timeout = 5, write_timeout = 10, read_timeout = 15)
      @open_timeout = open_timeout
      @write_timeout = write_timeout
      @read_timeout = read_timeout
    end

    def post(request)
      uri = URI(request.url)
      http = build_client(uri)
      req = build_post(uri, request)
      connect!(http)
      response = send_request!(http, req)
      status = SpinNotify::Validation.parse_uint(response.code, 0)
      HTTPResponse.new(status, collect_headers(response), response.body.to_s)
    end

    private

    def build_client(uri)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = "https".eql?(uri.scheme)
      http.open_timeout = @open_timeout
      http.write_timeout = @write_timeout
      http.read_timeout = @read_timeout
      http
    end

    def build_post(uri, request)
      req = Net::HTTP::Post.new(uri.request_uri)
      request.headers.each { |name, value| req[name] = value }
      req.body = request.body
      req
    end

    def connect!(http)
      http.start
    rescue Net::OpenTimeout, SystemCallError, SocketError, IOError, OpenSSL::SSL::SSLError => e
      raise TransportError.new("connect failed: #{e.class.name}", false)
    end

    def send_request!(http, req)
      http.request(req)
    rescue Net::ReadTimeout, Net::WriteTimeout, IOError, SystemCallError,
           OpenSSL::SSL::SSLError, Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError, Net::ProtocolError => e
      raise TransportError.new("no answer after sending: #{e.class.name}", true)
    ensure
      http.finish if http.started?
    end

    def collect_headers(response)
      headers = {}
      response.each_header { |name, value| headers[String(name).downcase] = value }
      headers
    end
  end

  # Scripted answers, in order. Each is an HTTPResponse or a TransportError to raise.
  class FakeTransport
    attr_reader :requests

    def initialize(answers)
      @answers = answers
      @requests = []
    end

    def post(request)
      @requests << request
      answer = @answers.shift
      case answer
      when TransportError then raise answer
      else answer
      end
    end
  end
end
