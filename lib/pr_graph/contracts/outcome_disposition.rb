# frozen_string_literal: true

module PrGraph
  module Contracts
    class OutcomeDisposition
      def initialize(clauses, projection:, planned_uncovered:, checks:)
        @clauses = clauses
        @projection = projection
        @planned_uncovered = planned_uncovered
        @checks = checks
      end

      def finalize!(requested, contract:)
        checks.fail!("DONE requires an outcome disposition JSON object") unless requested.is_a?(Hash)
        checks.exact_fields!(requested, fields: ["clauses"], label: "terminal disposition")
        items = finalized_items(requested["clauses"], statuses: contract.fetch("terminal_statuses"))
        validate_clause_set!(items.map { |item| item.fetch("outcome_id") })
        {"outcome_coverage_version" => contract.fetch("outcome_coverage_version"), "clauses" => items}
      end

      private

      attr_reader :clauses, :projection, :planned_uncovered, :checks

      def finalized_items(items, statuses:)
        checks.array!(items, label: "terminal disposition clauses").map.with_index do |item, index|
          finalize_item!(item, statuses: statuses, label: "terminal disposition item #{index + 1}")
        end
      end

      def finalize_item!(item, statuses:, label:)
        validate_item!(item, statuses: statuses, label: label)
        current = projection.fetch("clauses").fetch(item["outcome_id"])
        return covered_record(item, current: current, label: label) if item["status"] == "covered"

        non_covered_record(item, current: current, label: label)
      end

      def validate_item!(item, statuses:, label:)
        checks.object!(item, label: label)
        id = item["outcome_id"]
        checks.fail!("#{label} names unknown outcome clause #{id.inspect}") unless clauses.include?(id)
        checks.fail!("#{label} has unsupported status #{item['status'].inspect}") unless statuses.include?(item["status"])
      end

      def covered_record(item, current:, label:)
        checks.exact_fields!(item, fields: %w[outcome_id status], label: label)
        id = item["outcome_id"]
        checks.fail!("#{id} cannot be covered while current evidence is #{current.fetch('state')}") unless current.fetch("state") == "covered"
        item.merge("reason" => nil, "evidence" => current.fetch("supports"))
      end

      def non_covered_record(item, current:, label:)
        checks.exact_fields!(item, fields: %w[outcome_id status reason], label: label)
        checks.text!(item["reason"], label: "#{label} reason")
        validate_non_covered!(item, current: current)
        record = item.merge("evidence" => OutcomeEvidence.unique(current.fetch("supports") + current.fetch("contradictions")))
        item["status"] == "waived" ? record.merge("waiver" => current.fetch("waiver")) : record
      end

      def validate_non_covered!(item, current:)
        id = item.fetch("outcome_id")
        status = item.fetch("status")
        checks.fail!("#{id} was not deliberately excluded by PLAN") if status == "deliberately_excluded" && !planned_uncovered.include?(id)
        checks.fail!("#{id} was not waived by an operator scope ruling") if status == "waived" && current.fetch("state") != "waived"
      end

      def validate_clause_set!(seen)
        duplicates = checks.duplicates(seen)
        checks.fail!("terminal disposition contains duplicate outcome clause(s): #{duplicates.join(', ')}") if duplicates.any?
        missing = clauses - seen
        checks.fail!("terminal disposition leaves outcome clause(s) undeclared: #{missing.join(', ')}") if missing.any?
      end
    end
  end
end
