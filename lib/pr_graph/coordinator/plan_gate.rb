# frozen_string_literal: true

module PrGraph
  class Coordinator
    class PlanGate
      include Component

      # PLAN may validate before saving either artifact.
      def validate_plan!(implementation_plan, test_plan:)
        runtime.run_lock.with_lock { validate_plan(implementation_plan, test_plan: test_plan, state: runtime.run_state.load_state) }
      end

      def validate_plan(implementation, test_plan:, state:)
        triage = required_triage(state)
        runtime.outcome_contract.validate_plan!(triage, implementation_plan: implementation, test_plan: test_plan)
        return unless reproduction_required?(state)

        validate_repro_plan!(implementation, test_plan: test_plan, state: state)
      end

      def investigation_scope(state)
        report, duplicate = runtime.artifact_index.current_artifacts(state, family: "investigation_report")
        return [] unless report
        error!("scope requires exactly one current investigation report") if duplicate
        AuditScope.rulings_from(runtime.artifact_index.read_structured_artifact!(report), attempt_id: report.fetch("attempt_id"))
      end

      def reproduction_required?(state)
        runtime.policy.fetch("nodes").key?("REPRODUCE") && !runtime.pinned_workflow.skipped_for_run?("REPRODUCE", state: state)
      end

      private

      def required_triage(state)
        triage = runtime.artifact_index.current_artifacts(state, family: "triage_brief").first
        error!("PLAN requires exactly one current triage_brief") unless triage
        runtime.artifact_index.read_structured_artifact!(triage)
      end

      def validate_repro_plan!(implementation, test_plan:, state:)
        repro = runtime.artifact_index.current_artifacts(state, family: "repro_report")
        error!("PLAN requires exactly one current repro_report") unless repro.one?
        report = runtime.artifact_index.read_structured_artifact!(repro.first)
        runtime.repro_contract.validate_plan!(report, implementation_plan: implementation, test_plan: test_plan)
      end
    end
  end
end
