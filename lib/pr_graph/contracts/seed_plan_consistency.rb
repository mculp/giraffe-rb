# frozen_string_literal: true

module PrGraph
  module Contracts
    class SeedPlanConsistency
      def initialize(checks:)
        @checks = checks
      end

      def validate!(manifest, plan:)
        validate_context!(manifest, plan: plan)
        validate_scenarios!(manifest["scenarios"], scenarios: plan["scenarios"])
        states = active_states(manifest["scenarios"], scenarios: plan["scenarios"])
        validate_states!(states, status: manifest["status"])
      end

      private

      attr_reader :checks

      def validate_context!(manifest, plan:)
        %w[run_id candidate_sha target].each do |field|
          checks.fail!("seed manifest #{field} does not match its plan") unless manifest[field] == plan[field]
        end
      end

      def validate_scenarios!(results, scenarios:)
        expected_ids = scenarios.map { |scenario| scenario.fetch("id") }
        actual_ids = results.map { |result| result.fetch("id") }
        checks.fail!("seed manifest scenarios do not match its plan") unless actual_ids == expected_ids
      end

      def active_states(results, scenarios:)
        scenarios.zip(results).filter_map { |scenario, result| active_state!(scenario, result: result) }
      end

      def active_state!(scenario, result:)
        return result["status"] unless scenario["ruby"].nil?

        checks.fail!("non-mutating seed scenario must remain skipped") unless result["status"] == "skipped"
        nil
      end

      def validate_states!(states, status:)
        case status
        when "prepared", "running" then validate_pending!(states)
        when "succeeded" then validate_succeeded!(states)
        else validate_incomplete!(states, status: status)
        end
      end

      def validate_incomplete!(states, status:)
        return validate_failed!(states) if status == "failed"

        validate_uncertain!(states) if status == "uncertain"
      end

      def validate_pending!(states)
        checks.fail!("unresolved seed scenario state is inconsistent") unless states.all? { |state| state == "pending" }
      end

      def validate_uncertain!(states)
        allowed = %w[pending succeeded failed rolled_back skipped]
        checks.fail!("uncertain seed contains an invalid scenario state") unless (states - allowed).empty?
      end

      def validate_succeeded!(states)
        checks.fail!("successful seed has an incomplete scenario") unless states.all? { |state| state == "succeeded" }
      end

      def validate_failed!(states)
        checks.fail!("failed seed must identify exactly one failed scenario") unless states.count("failed") == 1
        checks.fail!("failed seed contains an invalid scenario state") unless (states - %w[rolled_back failed skipped]).empty?
      end
    end
  end
end
