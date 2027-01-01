# LINE and Discord through spin-line and spin-cord, with their HTTP answers scripted.
# Identical output on CRuby and Spinel.
require "json"
require "spin_notify"
require "spin_notify/line"
require "spin_notify/discord"

class LineServer
  attr_reader :requests

  def initialize(answers)
    @answers = answers
    @requests = []
  end

  def request(method, url, headers, body)
    @requests << "#{method} #{url} #{headers["x-line-retry-key"]} #{body}"
    answer = @answers.shift
    raise IOError, "lost" if answer.nil?

    answer
  end
end

class DiscordServer
  attr_reader :requests

  def initialize(answers)
    @answers = answers
    @requests = []
  end

  def request(method, url, _headers, body)
    @requests << "#{method} #{url} #{body}"
    answer = @answers.shift
    raise IOError, "lost" if answer.nil?

    answer
  end
end

def notice(channel, to, line = "Hello Ada", key = "spin_notify/b-1/guest:7/#{channel}")
  SpinNotify::Notice.new(key:, channel:, to:, subject: "Booked", lines: [line], locale: "en")
end

def line(status, body) = SpinLine::Answer.new(status, body)
def cord(status, body, headers = {}) = SpinCord::Answer.new(status, body, headers)

def line_adapter(server) = SpinNotify::LineAdapter.new(SpinLine::Client.new("SECRET", api: "https://line.test", transport: server))
def discord_adapter(server) = SpinNotify::DiscordAdapter.new(SpinCord::Client.new("SECRET", api: "https://discord.test", transport: server))

def check_line
  server = LineServer.new([line(200, "{}"), line(200, "{}"), line(200, "{}")])
  adapter = line_adapter(server)
  puts "line: #{adapter.deliver(notice("line", "U1"))}"
  adapter.deliver(notice("line", "U1"))
  adapter.deliver(notice("line", "U1", "Hello Ada", "another"))
  puts server.requests
end

def check_line_answers
  puts "line too long: #{line_adapter(LineServer.new([])).deliver(notice("line", "U1", "\u{1F600}" * 2497))}"
  cases = [
    ["already taken", line(409, "{\"message\":\"The retry key is already accepted\"}")],
    ["rate limit", line(429, "{\"message\":\"The API rate limit has been exceeded. Try again later.\"}")],
    ["monthly limit", line(429, "{\"message\":\"You have reached your monthly limit.\"}")],
    ["bad id", line(400, "{\"message\":\"The property, 'to', in the request body is invalid\"}")],
    ["bad token", line(401, "{}")],
    ["server error", line(500, "{}")],
    ["not json", line(200, "<html>")]
  ]
  cases.each { |label, answer| puts "line #{label}: #{line_adapter(LineServer.new([answer])).deliver(notice("line", "U1"))}" }
  puts "line lost: #{line_adapter(LineServer.new([])).deliver(notice("line", "U1"))}"
end

def check_discord
  server = DiscordServer.new([cord(200, "{\"id\":\"11\"}"), cord(200, "{\"id\":\"77\"}"), cord(200, "{\"id\":\"12\"}")])
  adapter = discord_adapter(server)
  puts "discord: #{adapter.deliver(notice("discord", "5"))}"
  puts "direct: #{adapter.deliver(notice("discord", "user:9", "*a* [b](https://evil.test) https://ok.test/a_b"))}"
  puts server.requests
end

def check_discord_answers
  puts "discord too long: #{discord_adapter(DiscordServer.new([])).deliver(notice("discord", "5", "_" * 1000))}"
  cases = [
    ["rate limit", cord(429, "{\"retry_after\":20.4,\"global\":false}")],
    ["closed to messages", cord(403, "{\"code\":50007}")],
    ["unknown channel", cord(404, "{\"code\":10003}")],
    ["server error", cord(502, "<html>")]
  ]
  cases.each { |label, answer| puts "discord #{label}: #{discord_adapter(DiscordServer.new([answer])).deliver(notice("discord", "5"))}" }
  puts "discord lost: #{discord_adapter(DiscordServer.new([])).deliver(notice("discord", "5"))}"
end

check_line
check_line_answers
check_discord
check_discord_answers
