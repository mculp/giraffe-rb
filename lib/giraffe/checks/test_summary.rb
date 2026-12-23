# frozen_string_literal: true

require_relative "runner_summaries"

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

      def self.failed_assertion?(check)
        check["test_summary"].to_a.any? { |suite| suite["failures"].to_i.positive? && suite["assertion_failure"] != false }
      end

      def self.read(output)
        text = output.scrub
        suites = suite_rows(text)
        return suites unless suites.empty?
        counts = runner_counts(RunnerSummaries.clean(text))
        counts.empty? ? [] : [counts]
      end

      def self.suite_rows(text)
        text.scan(SUITE).first(200).map { |name, *values| FIELDS.zip([name, *values.map { |value| Integer(value, exception: false) }]).to_h }
      end

      def self.runner_counts(clean)
        minitest(clean).then { |counts| counts.empty? ? RunnerSummaries.read(clean) : counts }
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
        clean = RunnerSummaries.clean(text)
        return RunnerSummaries.python_unittest(clean) if RunnerSummaries.python_unittest?(clean)
        tap_counts(text)
      end

      def self.tap_counts(text)
        cases = text.scan(TAP)
        skips = cases.count { |line| line.match?(/#\s*SKIP\b/i) } + text.scan(/^skip:/i).size
        counts = {"skips" => skips}
        cases.empty? ? counts : counts.merge("runs" => cases.size, "failures" => cases.count { |line| line.start_with?("not ") })
      end

      private_class_method :suite_rows, :runner_counts, :minitest, :other_counts, :tap_counts
    end
  end
end
