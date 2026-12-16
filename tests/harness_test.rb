# frozen_string_literal: true

# Compatibility entry point for the shell runner and direct Minitest filters.
module HarnessTestSuite
  def self.load
    files = ENV.delete("GIRAFFE_HARNESS_FILES")
    suites = files ? files.split("\n") : Dir[File.join(__dir__, "harness_*_test.rb")]
    suites.each { |file| require File.expand_path(file) }
  end
end

HarnessTestSuite.load
