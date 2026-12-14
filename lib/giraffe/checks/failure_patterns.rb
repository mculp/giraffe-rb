# frozen_string_literal: true

module Giraffe
  class Checks
    # Line-level failure recognition for check excerpts, ignoring passing lines that contain words like "failure".
    module FailurePatterns
      SECTION_HEADER = /\A==\s+(\S+)/
      FAILED_SECTION = /\AFAILED:\s+(\S+)/
      PASSING = /\A\s*(?:ok\s+\d+\b|[✔✓]\s|PASS\b|==\s)/
      FAILURE = Regexp.union(
        /\A\s*\d+\)\s+(?:Failure|Error):/,
        /\A\s*(?:Failures|Failed examples|failing tests):\s*\z/i,
        /\A\s*Failure\/Error:/,
        /\A\s*(?:FAIL|FAILED|ERROR)(?::|\s+\S|\t\S)/,
        /\A\s*---\s+FAIL:\s+/,
        /\A\s*(?:not ok\s+\d+|[✖✗✘]\s+)/,
        /\A\s*●\s+\S/,
        /\A\s*Traceback \(most recent call last\):/,
        /\A\s*thread '.*' panicked at /,
        /\A\s*assertion\b.*failed/i,
        /\A\s*(?:Expected|Actual|Received)\s*:/,
        /\A\s*(?:[A-Z][\w:]*Error|Minitest::Assertion|Exception)\b[:\s\[]/,
        /\A\s*E\s{2,}\S/,
        /\A\s*(?:fatal|error)(?:\[[^\]]+\])?:/i,
        /:\d+:in\s+[`'"].*\([A-Z][\w:]*(?:Error|Exception|Assertion)\)\s*\z/,
        /\b\d+\s+(?:runs?|examples?|tests?),\s.*\b[1-9]\d*\s+(?:failures?|errors?)\b/i
      )

      def self.any?(text) = text.each_line.any? { |line| failure_line?(line) }
      def self.failure_line?(line) = !line.match?(PASSING) && line.match?(FAILURE)
    end
  end
end
