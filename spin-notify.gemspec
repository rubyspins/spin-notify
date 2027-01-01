require_relative "lib/spin_notify/version"

Gem::Specification.new do |spec|
  spec.name = "spin-notify"
  spec.version = SpinNotify::VERSION
  spec.authors = ["Ruby Spins Maintainers"]
  spec.summary = "Write a notification once and send it by email, LINE, Discord, Telegram or any channel you add, now or from a durable queue."
  spec.description = "Notifications with adapters for any mail server, Resend, LINE, Discord, Telegram and your own channels, " \
                     "and optional durable delivery with spin-jobs and spin-off, on CRuby and Spinel."
  spec.homepage = "https://github.com/rubyspins/spin-notify"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.4"

  spec.files = [
    "CHANGELOG.md",
    "LICENSE",
    "README.md",
    "spin.toml",
    "spin-notify.rb",
    "spin_notify.rb",
    *Dir.glob("spin_notify/*.rb", base: __dir__).sort,
    *Dir.glob("lib/**/*.rb", base: __dir__).sort,
    *Dir.glob("sig/**/*.rbs", base: __dir__).sort
  ].uniq
  spec.require_paths = ["lib"]
  spec.add_development_dependency "rbs", ">= 3.4", "< 5"
  spec.metadata["homepage_uri"] = spec.homepage
  spec.metadata["source_code_uri"] = "https://github.com/rubyspins/spin-notify"
  spec.metadata["changelog_uri"] = "https://github.com/rubyspins/spin-notify/blob/main/CHANGELOG.md"
  spec.metadata["rubygems_mfa_required"] = "true"
end
