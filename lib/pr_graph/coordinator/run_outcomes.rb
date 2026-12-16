# frozen_string_literal: true

module PrGraph
  class Coordinator
    class RunOutcomes
      include Component

      def safe_outcome_context(state, verify_blobs:)
        outcome_context(state)
      rescue SystemCallError, ContractError
        raise if verify_blobs
        empty_context
      end

      def safe_outcome_coverage(state, verify_blobs:)
        ctx = state["outcome_context"]
        runtime.outcome_coverage.project!(state, clauses: ctx["clauses"], planned_uncovered: ctx["planned_uncovered"], waived: ctx.fetch("waived", {}))
      rescue ContractError
        raise if verify_blobs
        empty_coverage
      end

      def build_outcome_impact(attempt, state:)
        context = state.fetch("outcome_context")
        runtime.outcome_coverage.build_impact!(attempt, clauses: context.fetch("clauses"), prior: state.fetch("outcome_coverage"))
      end

      def completion_polarity(node, initial:, final:)
        if node == runtime.run_policy.writer_node && initial&.fetch("clean") && final&.fetch("clean") &&
           initial["content_sha256"] == final["content_sha256"]
          return "unchanged"
        end
        "advanced"
      end

      def build_outcome_disposition(node, requested:, state:)
        return terminal_disposition!(requested, state: state) if node == "DONE"

        error!("outcome disposition is valid only for DONE") if requested
        nil
      end

      private

      def terminal_disposition!(requested, state:)
        context = state.fetch("outcome_context")
        runtime.outcome_coverage.finalize!(requested, clauses: context.fetch("clauses"), projection: state.fetch("outcome_coverage"),
                                           planned_uncovered: context.fetch("planned_uncovered"))
      end

      def empty_context
        {"clauses" => [], "planned_uncovered" => [], "waived" => {}}
      end

      def empty_coverage
        {"outcome_coverage_version" => runtime.outcome_coverage.version, "clauses" => {}, "conflicts" => [],
         "uncovered" => [], "waived" => [], "history" => []}
      end

      def outcome_context(state)
        triage = runtime.artifact_index.current_artifacts(state, family: "triage_brief")
        return empty_context if triage.empty?
        error!("outcome coverage requires exactly one current triage brief") unless triage.one?
        triage_content = runtime.artifact_index.read_structured_artifact!(triage.first)
        register_projection(triage_content, state: state)
      end

      def register_projection(triage, state:)
        register = runtime.outcome_contract.validate_register!(triage)
        waivers = AuditScope.new(runtime.plan_gate.investigation_scope(state)).waivers
        {"clauses" => register.fetch("clause_ids"), "planned_uncovered" => planned_uncovered(triage, state: state), "waived" => waivers}
      end

      def planned_uncovered(triage, state:)
        implementation = runtime.artifact_index.current_artifacts(state, family: "implementation_plan")
        tests = runtime.artifact_index.current_artifacts(state, family: "test_plan")
        return [] if incomplete_plan?(implementation, tests: tests, state: state)

        validate_plan!(triage, implementation: implementation, tests: tests).fetch("uncovered_outcome_ids")
      end

      # PLAN saves its artifacts one at a time while the attempt is open.
      def incomplete_plan?(implementation, tests:, state:)
        return true if implementation.empty? && tests.empty?

        partial = (implementation + tests).all? { |artifact| state.dig("attempts", artifact["attempt_id"], "state") == "open" }
        partial && !(implementation.one? && tests.one?)
      end

      def validate_plan!(triage, implementation:, tests:)
        error!("outcome coverage requires one current implementation plan and test plan") unless implementation.one? && tests.one?
        plan = runtime.artifact_index.read_structured_artifact!(implementation.first)
        test_plan = runtime.artifact_index.read_structured_artifact!(tests.first)
        runtime.outcome_contract.validate_plan!(triage, implementation_plan: plan, test_plan: test_plan)
      end
    end
  end
end
