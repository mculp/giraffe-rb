# frozen_string_literal: true

module PrGraph
  module Contracts
    class RegressionRuns
      RESULTS = %w[pass fail untested].freeze

      def initialize(regression, checks:)
        @regression = regression
        @checks = checks
      end

      def validate_proof!(base_sha:, candidate_sha:)
        expected_runs(base_sha: base_sha, candidate_sha: candidate_sha).each do |side, (sha, result)|
          validate_run!(side, sha: sha, expected: result, allowed: [result])
        end
      end

      def validate_shape!(base_sha:, candidate_sha:)
        expected_runs(base_sha: base_sha, candidate_sha: candidate_sha).each do |side, (sha, result)|
          validate_run!(side, sha: sha, expected: result, allowed: RESULTS)
        end
      end

      private

      attr_reader :regression, :checks

      def expected_runs(base_sha:, candidate_sha:)
        {"base" => [base_sha, "fail"], "candidate" => [candidate_sha, "pass"]}
      end

      def validate_run!(side, sha:, expected:, allowed:)
        run = regression[side]
        checks.exact_fields!(run, fields: %w[sha result excerpt], label: "regression #{side} run")
        checks.fail!("regression #{side} run must be on #{sha}") unless run["sha"] == sha
        validate_result!(run["result"], side: side, expected: expected, allowed: allowed)
        checks.text!(run["excerpt"], label: "regression #{side} excerpt")
      end

      def validate_result!(result, side:, expected:, allowed:)
        detail = result == "untested" ? " (skipped execution is untested)" : ""
        checks.fail!("regression spec must #{expected} on the #{side}#{detail}") unless allowed.include?(result)
      end
    end
  end
end
