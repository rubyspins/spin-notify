require "spin_notify"

puts "version=#{SpinNotify::VERSION}"
puts "init_count=#{SpinNotify.init_count}"
puts "ascii=#{SpinNotify.label("ruby")}"
puts "trimmed=#{SpinNotify.label("  spinel  ")}"
puts "unicode=#{SpinNotify.label("ルビー ruby")}"
puts "tags=#{SpinNotify.join_tags(["ruby", "", "  ", "ルビー", nil, "native"])}"
puts "empty_tags=#{SpinNotify.join_tags([])}"

begin
  SpinNotify.label("   ")
  puts "blank_error=missed"
rescue ArgumentError => e
  puts "blank_error=#{e.message}"
end

begin
  SpinNotify.label(nil)
  puts "nil_error=missed"
rescue ArgumentError => e
  puts "nil_error=#{e.message}"
end
