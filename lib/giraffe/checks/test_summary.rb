# frozen_string_literal: true

module Giraffe
  class Checks
    # bin/test emits one line per suite. Keep the bounded numeric evidence before excerpting the output.
    module TestSummary
      SUITE = %r{^GIRAFFE_TEST_SUITE ((?:tests|evals)/[\w./-]{1,180}) (\d{1,3}) (\d{1,9}|-) (\d{1,9}|-) (\d{1,9}|-) (\d{1,9})$}
      MINITEST = /^(\d+) runs?, \d+ assertions?, (\d+) failures?, (\d+) errors?, (\d+) skips?$/
      TAP = /^(?:not )?ok \d+(?:[ :].*)?$/
      COUNTS = %w[runs failures errors skips].freeze
      FIELDS = %w[suite exit_code].concat(COUNTS).freeze

      def self.skipped?(check)
        check["test_summary"].to_a.any? { |suite| suite["skips"].to_i.positive? || suite["runs"] == 0 }
      end

      def self.failed_assertion?(check) = check["test_summary"].to_a.any? { |suite| suite["failures"].to_i.positive? }

      def self.read(output)
        text = output.scrub
        suites = text.scan(SUITE).first(200).map { |name, *values| FIELDS.zip([name, *values.map { |value| Integer(value, exception: false) }]).to_h }
        return suites unless suites.empty?
        minitest(text).then { |counts| counts.empty? ? [] : [counts] }
      end

      def self.minitest(text)
        text.scan(MINITEST).each_with_object({}) do |values, total|
          COUNTS.zip(values.map(&:to_i)).each { |key, count| total[key] = total.fetch(key, 0) + count }
        end
      end

      def self.suite_line(name:, status:, text:)
        counts = minitest(text)
        counts = other_counts(text) if counts.empty?
        values = COUNTS.map { |key| counts.fetch(key, "-") }
        "GIRAFFE_TEST_SUITE #{name} #{status} #{values.join(' ')}"
      end

      def self.other_counts(text)
        return python_counts(text) if text.match?(/^Ran \d+ tests? in /)
        cases = text.scan(TAP)
        skips = cases.count { |line| line.match?(/#\s*SKIP\b/i) } + text.scan(/^skip:/i).size
        counts = {"skips" => skips}
        cases.empty? ? counts : counts.merge("runs" => cases.size, "failures" => cases.count { |line| line.start_with?("not ") })
      end

      def self.python_counts(text)
        outcome = text[/^(?:OK|FAILED) ?\(([^\n]+)\)$/, 1].to_s
        {"runs" => text[/^Ran (\d+) tests? in /, 1].to_i, "skips" => outcome[/skipped=(\d+)/, 1].to_i,
         "failures" => outcome[/failures=(\d+)/, 1].to_i, "errors" => outcome[/errors=(\d+)/, 1].to_i}
      end

      private_class_method :minitest, :other_counts, :python_counts
    end
  end
end
