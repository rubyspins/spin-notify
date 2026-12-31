# frozen_string_literal: true

# Operator CLI for queued notifications in the app's SQLite database.
# Prints job ids, delivery keys, states and outcome words; never an address, name,
# token or message text.
require "spinoff"
require "spin_jobs"
require "spin_notify/later"

if ARGV.length < 2
  warn "usage: outbox_cli.rb DB counts | failed | show ID | retry ID | dismiss ID [NOTE] | prune [DAYS]"
  exit 2
end
unless File.exist?(ARGV[0])
  warn "no database at #{ARGV[0]}"
  exit 2
end

db = Spinoff.sqlite(ARGV[0], busy_timeout: 2000)
SpinJobs.install(db)
SpinNotify::DeliveryHandler.install(db)
SpinNotify::Ops.run(SpinJobs::Queue.new(db), db, ARGV[1..]).each { |line| puts line }
db.close
