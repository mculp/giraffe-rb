# frozen_string_literal: true

module PrGraph
  module Contracts
    class ReproPlan
      def initialize(checks:)
        @checks = checks
      end

      def validate!(report, implementation_plan:, test_plan:)
        return if report.fetch("status") == "not_applicable"

        checks.fail!("PLAN must cite the repro_report as reproduction evidence") unless cites_report?(implementation_plan)
        return if report.fetch("status") == "not_reproduced"

        validate_reruns!(report.fetch("clause_ids"), coverage: test_plan.fetch("coverage"))
      end

      private

      attr_reader :checks

      def cites_report?(implementation_plan)
        implementation_plan.fetch("steps").any? do |step|
          step.fetch("evidence").any? { |item| item["kind"] == "reproduction" && item["ref"] == "repro_report" }
        end
      end

      def validate_reruns!(ids, coverage:)
        planned = coverage.to_h { |item| [item["outcome_id"], item] }
        ids.each { |id| validate_rerun!(id, item: planned[id]) }
      end

      def validate_rerun!(id, item:)
        return if item && item["status"] == "planned" && item["planned_node"] == "VERIFY"

        checks.fail!("repro clause #{id} must be planned for VERIFY so the repro is re-run against the candidate")
      end
    end
  end
end
