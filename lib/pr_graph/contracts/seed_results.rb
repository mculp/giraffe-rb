# frozen_string_literal: true

module PrGraph
  module Contracts
    class SeedResults
      RESULT_KEYS = %w[description id idempotency_key mutations status].freeze
      MUTATION_KEYS = %w[action changed cleanup created current identity kind previous].freeze
      SCENARIO_STATUSES = %w[pending skipped succeeded failed rolled_back].freeze
      MUTATION_ACTIONS = %w[created reused updated unchanged enabled already_enabled external].freeze

      def initialize(checks:, seed_contract:)
        @checks = checks
        @seed_contract = seed_contract
      end

      def validate!(results, run_id:)
        identities = {}
        checks.array!(results, label: "seed manifest scenarios").each_with_index do |result, index|
          validate_result!(result, label: "seed result #{index + 1}", run_id: run_id)
          validate_mutations!(result, identities: identities)
        end
      end

      private

      attr_reader :checks, :seed_contract

      def validate_result!(result, label:, run_id:)
        checks.exact_keys!(result, fields: RESULT_KEYS, label: label)
        id = result["id"]
        checks.fail!("seed result id is invalid") unless id.is_a?(String) && id.match?(SeedPlan::SCENARIO_ID)
        checks.identity!(result["description"], label: "seed result description")
        validate_result_status!(result, run_id: run_id)
      end

      def validate_result_status!(result, run_id:)
        checks.identity!(result["idempotency_key"], label: "seed result idempotency_key")
        expected = seed_contract.stable_key(run_id, scenario_id: result["id"], label: "scenario")
        checks.fail!("seed result idempotency key is not derived from run and scenario identity") unless result["idempotency_key"] == expected
        checks.fail!("seed result status is invalid") unless SCENARIO_STATUSES.include?(result["status"])
      end

      def validate_mutations!(result, identities:)
        checks.array!(result["mutations"], label: "seed mutations").each do |mutation|
          validate_mutation!(mutation)
          record_mutation!(mutation, scenario_id: result["id"], identities: identities)
        end
      end

      def record_mutation!(mutation, scenario_id:, identities:)
        key = [scenario_id, mutation["kind"], mutation["identity"]]
        checks.fail!("duplicate seed mutation identity #{key.join(':')}") if identities.key?(key)
        identities[key] = true
      end

      def validate_mutation!(mutation)
        checks.exact_keys!(mutation, fields: MUTATION_KEYS, label: "seed mutation")
        %w[kind identity cleanup].each { |field| checks.identity!(mutation[field], label: "seed mutation #{field}") }
        checks.fail!("seed mutation action is invalid") unless MUTATION_ACTIONS.include?(mutation["action"])
        checks.fail!("seed mutation created must be boolean") unless [true, false].include?(mutation["created"])
        checks.fail!("seed mutation changed must be boolean") unless [true, false].include?(mutation["changed"])
      end
    end
  end
end
