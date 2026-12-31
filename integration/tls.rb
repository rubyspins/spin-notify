# Sends one notification through NetHTTPTransport to a local HTTPS server so native
# builds verify TLS handshake and certificate validation.
require "spin_notify"
require "spin_notify/http"
require "spin_notify/telegram"

class ProbeTemplates
  def subject(event) = "[#{event.field("severity")}] #{event.field("title")}"
  def lines(event) = ["#{event.field("host")}: #{event.field("detail")}"]
end

port = ARGV.empty? ? "0" : ARGV[0]
resolver = SpinNotify::FixtureResolver.new({ "telegram:guest" => "1" })
event = SpinNotify::Event.new("evt-tls", "telegram", "guest", "ops_alert", "en",
  { "severity" => "info", "title" => "tls", "host" => "localhost", "detail" => "probe" })
adapter = SpinNotify::TelegramAdapter.new("0:fixture", SpinNotify::NetHTTPTransport.new(2, 2, 2), api: "https://localhost:#{port}")
puts "https localhost:#{port} => #{adapter.deliver(SpinNotify.render(event, resolver, ProbeTemplates.new))}"
