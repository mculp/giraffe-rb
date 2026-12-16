# frozen_string_literal: true

module PrGraph
  class Coordinator
    class DeferredDelivery
      include Component

      # Release a DONE lease before rerunning a gate. The saved attempt stays in history.
      def defer_delivery(node, attempt_id:, gate:)
        runtime.run_lock.with_lock do
          state = runtime.run_state.load_state
          attempt = runtime.attempt_index.require_open_attempt!(state, node: node, attempt_id: attempt_id)
          close_deferred_delivery(attempt, gate: gate, state: state)
        end
      end

      private

      def close_deferred_delivery(attempt, gate:, state:)
        id = attempt.fetch("attempt_id")
        error!("invalid delivery refresh") unless attempt["node"] == "DONE" && DELIVERY_REFRESH.key?(gate)
        result = deferred_delivery_result(id, gate: gate, state: state)
        runtime.write_manifest!(runtime.manifest_path(id, kind: "result"), manifest: result)
        runtime.emit(deferred_delivery_event(attempt))
      end

      def deferred_delivery_result(id, gate:, state:)
        lease = runtime.lease_read.read_lease!(id)
        fingerprint = runtime.worktree.verify_reader!("DONE", lease: lease)
        coverage = deferred_coverage(id, state: state)
        closure = Closure.new(state: "deferred", final_fingerprint: fingerprint, recovery: {"command" => "defer_delivery", "gate" => gate}, coverage: coverage)
        runtime.lease_builder.completion_manifest(lease, closure: closure)
      end

      def deferred_coverage(id, state:)
        input = OutcomeCoverage::ImpactAttempt.new(node: "DONE", attempt_id: id, outputs: [], polarity: "advanced")
        impact = runtime.run_outcomes.build_outcome_impact(input, state: state)
        CoverageResult.new(impact: impact, disposition: nil)
      end

      def deferred_delivery_event(attempt)
        {"e" => "node", "node" => "DONE", "phase" => "done", "label" => "Delivery gate changed",
         "attempt_id" => attempt.fetch("attempt_id"), "iteration" => attempt.fetch("iteration")}
      end
    end
  end
end
