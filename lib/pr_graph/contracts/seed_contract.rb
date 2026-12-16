# frozen_string_literal: true

require "digest"
require "json"
require_relative "field_assertions"
require_relative "seed_target"
require_relative "seed_plan"
require_relative "seed_cleanup"
require_relative "seed_results"
require_relative "seed_manifest"
require_relative "seed_plan_consistency"

module PrGraph
  class SeedContract
    class SeedError < ContractError; end

    PLAN_KEYS = Contracts::SeedPlan::PLAN_KEYS
    TARGET_KEYS = Contracts::SeedTarget::TARGET_KEYS
    SCENARIO_KEYS = Contracts::SeedPlan::SCENARIO_KEYS
    MANIFEST_KEYS = Contracts::SeedManifest::MANIFEST_KEYS
    RUNNER_KEYS = Contracts::SeedManifest::RUNNER_KEYS
    RESULT_KEYS = Contracts::SeedResults::RESULT_KEYS
    MUTATION_KEYS = Contracts::SeedResults::MUTATION_KEYS
    CLEANUP_KEYS = Contracts::SeedCleanup::CLEANUP_KEYS
    CLEANUP_ACTION_KEYS = Contracts::SeedCleanup::CLEANUP_ACTION_KEYS
    ERROR_KEYS = Contracts::SeedManifest::ERROR_KEYS

    PLAN_TARGETS = Contracts::SeedTarget::PLAN_TARGETS
    MANIFEST_STATUSES = Contracts::SeedManifest::MANIFEST_STATUSES
    SCENARIO_STATUSES = Contracts::SeedResults::SCENARIO_STATUSES
    CLEANUP_STATUSES = Contracts::SeedCleanup::CLEANUP_STATUSES
    ACTION_STATUSES = Contracts::SeedCleanup::ACTION_STATUSES
    MUTATION_ACTIONS = Contracts::SeedResults::MUTATION_ACTIONS
    SCENARIO_ID = Contracts::SeedPlan::SCENARIO_ID
    LABEL = /\A[A-Za-z0-9][A-Za-z0-9._:-]{0,127}\z/.freeze
    SHA256 = /\A[0-9a-f]{64}\z/.freeze


    def initialize(checks: Contracts::FieldAssertions.new(error_class: SeedError))
      @checks = checks
    end

    def validate_plan!(plan)
      build_plan_validator.validate!(plan)
      plan
    end

    def validate_manifest!(manifest, plan: nil)
      build_manifest_validator.validate!(manifest)
      validate_consistency!(manifest, plan: plan) if plan
      manifest
    end

    def active_scenarios(plan)
      validate_plan!(plan)
      plan.fetch("scenarios").reject { |scenario| scenario["ruby"].nil? }
    end

    def stable_key(run_id, scenario_id:, label:)
      checks.uuid!(run_id, label: "seed run_id")
      checks.fail!("seed scenario id is invalid") unless scenario_id.is_a?(String) && scenario_id.match?(SCENARIO_ID)
      checks.fail!("seed key label is invalid") unless label.is_a?(String) && label.match?(LABEL)

      "prg-#{Digest::SHA256.hexdigest([run_id.downcase, scenario_id, label].join("\0"))[0, 28]}"
    end

    private

    attr_reader :checks

    def validate_consistency!(manifest, plan:)
      validate_plan!(plan)
      build_plan_consistency.validate!(manifest, plan: plan)
    end

    def build_target
      Contracts::SeedTarget.new(checks: checks)
    end

    def build_plan_validator
      Contracts::SeedPlan.new(checks: checks, target: build_target)
    end

    def build_manifest_validator
      Contracts::SeedManifest.new(checks: checks, target: build_target, cleanup: build_cleanup, results: build_results)
    end

    def build_results
      Contracts::SeedResults.new(checks: checks, seed_contract: self)
    end

    def build_cleanup
      Contracts::SeedCleanup.new(checks: checks)
    end

    def build_plan_consistency
      Contracts::SeedPlanConsistency.new(checks: checks)
    end
  end
end
