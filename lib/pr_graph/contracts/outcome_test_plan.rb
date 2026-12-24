# frozen_string_literal: true

require_relative "outcome_scenarios"

module PrGraph
  module Contracts
    class OutcomeTestPlan
      def initialize(rules, language:, checks:)
        @rules = rules
        @language = language
        @checks = checks
      end

      def projection(plan, clause_ids:)
        validate_shape!(plan, clause_ids: clause_ids)
        coverage = checks.populated_array!(plan["coverage"], label: "test plan coverage")
        coverage.each_with_index { |item, index| validate_coverage!(item, label: "coverage item #{index + 1}", clause_ids: clause_ids) }
        validate_clause_set!(coverage.map { |item| item.fetch("outcome_id") }, clause_ids: clause_ids)
        {"planned_outcome_ids" => ids_for(coverage, status: "planned"), "uncovered_outcome_ids" => ids_for(coverage, status: "uncovered")}
      end

      private

      attr_reader :rules, :language, :checks

      # Scenarios are optional, so a plan saved before they existed is still valid.
      def validate_shape!(plan, clause_ids:)
        planned = plan.is_a?(Hash) && plan.key?("scenarios")
        checks.exact_fields!(plan, fields: planned ? %w[coverage scenarios] : %w[coverage], label: "test plan")
        build_scenarios.validate!(plan["scenarios"], clause_ids: clause_ids) if planned
      end

      def build_scenarios = OutcomeScenarios.new(rules, language: language, checks: checks)

      def validate_clause_set!(seen, clause_ids:)
        duplicates = checks.duplicates(seen)
        checks.fail!("test plan contains duplicate outcome coverage: #{duplicates.join(', ')}") if duplicates.any?
        missing = clause_ids - seen
        checks.fail!("test plan leaves outcome clause(s) undeclared: #{missing.join(', ')}") if missing.any?
      end

      def ids_for(coverage, status:)
        coverage.filter_map { |item| item["outcome_id"] if item["status"] == status }.sort
      end

      def validate_coverage!(item, label:, clause_ids:)
        validate_fields!(item, label: label)
        checks.text!(item["outcome_id"], label: "#{label} outcome_id")
        language.clause_id!(item["outcome_id"], label: label, clause_ids: clause_ids)
        validate_disposition!(item, label: label)
      end

      def validate_fields!(item, label:)
        checks.object!(item, label: label)
        forbidden = item.keys & rules.fetch("forbidden_witness_fields")
        checks.fail!("#{label} contains concrete witness field(s): #{forbidden.join(', ')}") if forbidden.any?
        unknown = item.keys - rules.fetch("coverage_fields")
        checks.fail!("#{label} contains unknown field(s): #{unknown.join(', ')}") if unknown.any?
      end

      def validate_disposition!(item, label:)
        case item["status"]
        when "planned" then validate_planned!(item, label: label)
        when "uncovered" then validate_uncovered!(item, label: label)
        else checks.fail!("#{label} status must be planned or uncovered")
        end
      end

      def validate_planned!(item, label:)
        checks.exact_fields!(item, fields: %w[outcome_id status planned_node strategy], label: label)
        checks.fail!("#{label} has unsupported planned node #{item['planned_node'].inspect}") unless rules.fetch("planned_nodes").include?(item["planned_node"])
        language.mechanism_free!(item["strategy"], label: "#{label} strategy")
      end

      def validate_uncovered!(item, label:)
        checks.exact_fields!(item, fields: %w[outcome_id status reason], label: label)
        checks.text!(item["reason"], label: "#{label} reason")
      end
    end
  end
end
