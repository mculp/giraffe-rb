# frozen_string_literal: true

module PrGraph
  module Contracts
    class SeedPlan
      PLAN_KEYS = %w[candidate_sha run_id scenarios schema_version target].freeze
      SCENARIO_KEYS = %w[description id ruby].freeze
      SCENARIO_ID = /\A[a-z0-9][a-z0-9._-]{0,79}\z/.freeze

      def initialize(checks:, target:)
        @checks = checks
        @target = target
      end

      def validate!(plan)
        checks.exact_keys!(plan, fields: PLAN_KEYS, label: "seed plan")
        checks.fail!("seed plan schema_version must be 1") unless plan["schema_version"] == 1
        validate_context!(plan)
        validate_scenarios!(plan["scenarios"])
      end

      private

      attr_reader :checks, :target

      def validate_context!(plan)
        checks.uuid!(plan["run_id"], label: "seed run_id")
        checks.git_sha!(plan["candidate_sha"], label: "seed candidate_sha")
        target.validate!(plan["target"])
      end

      def validate_scenarios!(scenarios)
        ids = {}
        checks.array!(scenarios, label: "seed scenarios").each_with_index do |scenario, index|
          validate_scenario!(scenario, ids: ids, label: "seed scenario #{index + 1}")
        end
      end

      def validate_scenario!(scenario, ids:, label:)
        checks.exact_keys!(scenario, fields: SCENARIO_KEYS, label: label)
        record_id!(scenario["id"], ids: ids)
        checks.identity!(scenario["description"], label: "seed scenario description")
        ruby = scenario["ruby"]
        checks.fail!("seed scenario ruby must be null or a non-empty string") unless ruby.nil? || ruby.is_a?(String) && !ruby.strip.empty?
      end

      def record_id!(id, ids:)
        checks.fail!("seed scenario id is invalid") unless id.is_a?(String) && id.match?(SCENARIO_ID)
        checks.fail!("duplicate seed scenario id #{id}") if ids.key?(id)
        ids[id] = true
      end
    end
  end
end
