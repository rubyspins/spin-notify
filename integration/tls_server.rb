# Local self-signed HTTPS server for bin/check_later (CRuby only, never compiled).
require "openssl"
require "socket"

key = OpenSSL::PKey::RSA.new(2048)
cert = OpenSSL::X509::Certificate.new
cert.version = 2
cert.serial = 1
cert.subject = cert.issuer = OpenSSL::X509::Name.parse("/CN=localhost")
cert.public_key = key.public_key
cert.not_before = Time.now - 60
cert.not_after = Time.now + 3600
ext = OpenSSL::X509::ExtensionFactory.new(cert, cert)
cert.add_extension(ext.create_extension("subjectAltName", "DNS:localhost"))
cert.add_extension(ext.create_extension("basicConstraints", "CA:TRUE", true))
cert.sign(key, OpenSSL::Digest.new("SHA256"))
File.write(ARGV.fetch(0), cert.to_pem)

context = OpenSSL::SSL::SSLContext.new
context.cert = cert
context.key = key
tcp = TCPServer.new("127.0.0.1", 0)
server = OpenSSL::SSL::SSLServer.new(tcp, context)
$stdout.puts tcp.addr[1]
$stdout.flush

loop do
  begin
    client = server.accept
  rescue OpenSSL::SSL::SSLError
    next
  end
  head = +""
  head << client.readpartial(65_536) until head.include?("\r\n\r\n")
  length = head[/content-length: (\d+)/i, 1].to_i
  body = head.split("\r\n\r\n", 2)[1].to_s
  body << client.readpartial(65_536) while body.bytesize < length
  reply = "{\"ok\":true,\"result\":{\"message_id\":#{body.bytesize}}}"
  client.write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n" \
               "Content-Length: #{reply.bytesize}\r\nConnection: close\r\n\r\n#{reply}")
  client.close
rescue IOError, SystemCallError
  next
end
