# frozen_string_literal: true

module PrGraph
  class Coordinator
    class FailureEvents
      include Component

      def recovery(failure, reason:)
        {"command" => "fail", "reason" => reason, "findings" => failure.findings,
         "failure_id" => failure.failure_id, "revision" => failure.revision}
      end

      def record_finding(closing, evidence:, failure:, reason:)
        history = stop_history(closing, failure: failure)
        finding = finding_for(closing, evidence: evidence, failure: failure, reason: reason)
        runtime.failure_log.record(runtime.failure_path, execution_path: runtime.execution_path,
                                   run_id: runtime.run_id, session: runtime.session, finding: finding, stop_history: history)
      end

      def payloads(closing, failure:, reason:)
        events = []
        kind = runtime.run_policy.node_policy(closing.node).fetch("outcome_kind")
        events << failed_outcome(closing, kind: kind, findings: failure.findings) if kind
        events << repair_edge(closing, failure_id: failure.failure_id, reason: reason)
        events << closing.done_event
      end

      private

      def stop_history(closing, failure:)
        queue = closing.state.fetch("failure_queue")
        runtime.failure_log.stop_history(processed_batches: queue["processed"], failure_id: failure.failure_id, cleared_batch_ids: queue["cleared_batch_ids"])
      end

      def finding_for(closing, evidence:, failure:, reason:)
        {"failure_id" => failure.failure_id, "source_node" => closing.node, "source_attempt_id" => closing.attempt_id,
         "candidate_sha" => evidence.candidate, "revision" => failure.revision, "reason" => reason,
         "artifact_ids" => evidence.outputs.map { |artifact| artifact.fetch("artifact_id") }}
      end

      def failed_outcome(closing, kind:, findings:)
        error!("failed quality node requires a positive finding count") unless findings.is_a?(Integer) && findings.positive?
        {"e" => "outcome", "kind" => kind, "attempt_id" => closing.attempt_id, "pass" => false, "n" => findings}
      end

      def repair_edge(closing, failure_id:, reason:)
        {"e" => "edge", "from" => closing.node, "to" => runtime.run_policy.writer_node, "from_attempt_id" => closing.attempt_id,
         "reason" => reason, "finding_id" => failure_id}
      end
    end
  end
end
