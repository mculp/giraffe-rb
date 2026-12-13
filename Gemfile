# frozen_string_literal: true

source "https://rubygems.org"

gemspec

# The optional SQLite backend is installed separately (docs/running.md).
group :development do
  # The ratchet on Sandi Metz's rules. Not on RubyGems yet, so it comes from git at a full commit id.
  gem "sandi", git: "https://github.com/mculp/sandi", ref: "fc8d8150496f7e0d1514bc94d8b3c06d839e91d1"
  # The baseline's counts are this version's.
  gem "rubocop", "1.87.0"
end
