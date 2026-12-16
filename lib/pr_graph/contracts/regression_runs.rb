# frozen_string_literal: true

module PrGraph
  module Contracts
    class RegressionRuns
      RESULTS = %w[pass fail untested].freeze
      Revisions = Data.define(:base_sha, :candidate_sha)
      Expectation = Data.define(:side, :sha, :expected, :allowed)

      def initialize(regression, checks:)
        @regression = regression
        @checks = checks
      end

      def validate_proof!(**shas)
        expectations(Revisions.new(**shas), strict: true).each { |expectation| validate_run!(expectation) }
      end

      def validate_shape!(**shas)
        expectations(Revisions.new(**shas), strict: false).each { |expectation| validate_run!(expectation) }
      end

      private

      attr_reader :regression, :checks

      def expectations(revisions, strict:)
        [["base", revisions.base_sha, "fail"], ["candidate", revisions.candidate_sha, "pass"]].map do |side, sha, expected|
          Expectation.new(side: side, sha: sha, expected: expected, allowed: strict ? [expected] : RESULTS)
        end
      end

      def validate_run!(expectation)
        run = regression[expectation.side]
        checks.exact_fields!(run, fields: %w[sha result excerpt], label: "regression #{expectation.side} run")
        checks.fail!("regression #{expectation.side} run must be on #{expectation.sha}") unless run["sha"] == expectation.sha
        validate_result!(run["result"], expectation: expectation)
        checks.text!(run["excerpt"], label: "regression #{expectation.side} excerpt")
      end

      def validate_result!(result, expectation:)
        detail = result == "untested" ? " (skipped execution is untested)" : ""
        checks.fail!("regression spec must #{expectation.expected} on the #{expectation.side}#{detail}") unless expectation.allowed.include?(result)
      end
    end
  end
end
