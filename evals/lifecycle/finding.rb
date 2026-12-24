# frozen_string_literal: true

require "json"

# What the review bot says about one place in the code. A scenario's review.rb writes a list of these for the checkout
# it runs in to the file it is given, and the bot opens one thread for each rule the first time it is broken.
module Finding
  # Points at the first line of the file that matches, or at its first line.
  def self.build(rule, path:, line:, body:)
    number = File.readlines(path).index { |text| text.match?(line) }.to_i + 1
    {"rule" => rule, "path" => path, "line" => number, "body" => body}
  end

  def self.report(findings) = File.write(ARGV.fetch(0), JSON.generate(findings.compact))
end
