# Email through spin-mail: what each of its answers becomes, and a real conversation with a mail
# server on this machine. Identical output on CRuby and Spinel.
require "socket"
require "spin_notify"
require "spin_notify/mail"

class Failing
  def initialize(error) = @error = error
  def deliver(_message) = raise(@error)
end

SENDER = "Workshop <bookings@example.test>"

def notice(to = "ada@example.org")
  SpinNotify::Notice.new(key: "spin_notify/b-1/guest:7/email", channel: "email", to:, subject: "Booked", lines: ["Hello <Ada>"], locale: "en")
end

def adapter(mail) = SpinNotify::MailAdapter.new(mail, sender: SENDER)

def refusal
  yield
  "accepted"
rescue SpinNotify::Invalid => e
  e.message
end

box = SpinMail::TestDelivery.new
outcomes = Array.new(2) { adapter(box).deliver(notice) }
message = box.messages[0]
puts "outcome: #{outcomes[0]}"
puts "same message id for the same key: #{outcomes[0].provider_id == outcomes[1].provider_id}"
puts "message: #{message.from} | #{message.to} | #{message.subject}"
puts "bad address: #{refusal { adapter(box).deliver(notice("ada@@example.org")) }}"
puts "bad sender: #{refusal { SpinNotify::MailAdapter.new(box, sender: "Workshop") }}"

[SpinMail::PermanentError.new("550 no such user ada@example.org"), SpinMail::RelayError.new("login refused"),
 SpinMail::TemporaryError.new("450 try later")].each do |error|
  puts "#{error.class}: #{adapter(Failing.new(error)).deliver(notice)}"
end

server = TCPServer.new("127.0.0.1", 0)
port = server.addr[1]
received = []
thread = Thread.new do
  sock = server.accept
  sock.write("220 ready\r\n")
  while (line = sock.gets)
    command = line.strip
    received << command if command.start_with?("MAIL", "RCPT")
    if command == "DATA"
      sock.write("354 go on\r\n")
      while (data = sock.gets)
        received << data.strip if data.start_with?("Subject:", "Message-ID:")
        break if data.strip == "."
      end
    end
    sock.write(command == "QUIT" ? "221 bye\r\n" : "250 ok\r\n")
    break if command == "QUIT"
  end
  sock.close
end
smtp = SpinMail::SMTP.new(host: "127.0.0.1", port:, security: :none)
puts "smtp: #{adapter(smtp).deliver(notice)}"
thread.join
server.close
puts received
puts "no server: #{adapter(smtp).deliver(notice)}"
