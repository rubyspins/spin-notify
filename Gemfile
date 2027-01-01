source "https://rubygems.org"

gemspec

# Optional durable queue checks (integration/ and bin/strict)
group :test do
  gem "pg", "~> 1.5"
  gem "spin-cord", ">= 0.1", "< 1"
  gem "spin-jobs", ">= 0.4", "< 1"
  gem "spin-line", ">= 0.1", "< 1"
  gem "spin-mail", ">= 0.1", "< 1"
  gem "spin-off", ">= 0.16", "< 1"
  gem "sqlite3", "~> 2.0"
end

# bin/lint and bin/strict
group :lint do
  gem "spin-lint", "~> 0.3", require: false
end
