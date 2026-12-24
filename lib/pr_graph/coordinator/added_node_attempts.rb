# frozen_string_literal: true

module PrGraph
  class Coordinator
    # The attempts of the nodes a workflow added. They live in the same event log, leases and results as a core
    # stage's. The harness names the attempt, because its own record of what the node found is kept under that id.
    class AddedNodeAttempts
      include Component

      # Safe to repeat: an attempt already recorded, open or closed, is left as it is. Any other open attempt of the
      # node is one whose prerequisites changed under it, so it is closed first.
      def open_added_node(node, attempt_id:, worktree: nil)
        locked do |state|
          next if state.fetch("attempts").key?(attempt_id)
          retire(state, node: node, reason: "A new attempt replaced it")
          runtime.attempt_admission.open(Attempt.new(node: node, attempt_id: attempt_id), state: state, worktree: worktree)
        end
      end

      # Closes the attempt as completed, or as failed when a +reason+ is given. Repeating it changes nothing.
      def close_added_node(node, attempt_id:, reason: nil)
        locked do |state|
          attempt = state.fetch("attempts")[attempt_id]
          error!("unknown attempt #{attempt_id} of #{node}") unless attempt && attempt["node"] == node
          close(attempt, state: state, reason: reason) if attempt["state"] == "open"
        end
      end

      # Adds the closing event a stop left out after the result was saved, and says whether +partial+ was such a result. A
      # failure that goes back to BUILD is not: AttemptFailure wrote it and repeats it.
      def finish_added_node(partial)
        node, saved = partial.fetch_values("node", "retry")
        return false unless runtime.run_policy.added_node_policy(node) && (saved["command"] == "complete" || saved["failure_id"] == failure_id(node))
        close_added_node(node, attempt_id: partial.fetch("attempt_id"))
        true
      end

      def retire(state, reason:, node: nil)
        added = runtime.attempt_index.open_attempts(state).select { |attempt| runtime.run_policy.added_node_policy(attempt["node"]) }
        added.select { |attempt| node.nil? || attempt["node"] == node }.each { |attempt| close(attempt, state: state, reason: reason) }
      end

      private

      def locked = runtime.run_lock.with_lock { yield runtime.run_state.load_state }

      def close(attempt, state:, reason:)
        id = attempt.fetch("attempt_id")
        manifest = state.dig("manifests", id, "result")
        runtime.write_manifest!(runtime.manifest_path(id, kind: "result"), manifest: result(attempt, state: state, reason: reason)) unless manifest
        runtime.emit(attempt.slice("node", "attempt_id", "iteration").merge("e" => "node", "phase" => "done"))
      end

      def result(attempt, state:, reason:)
        lease = runtime.lease_read.read_lease!(attempt.fetch("attempt_id"))
        closure = Closure.new(state: reason ? "failed" : "completed", final_fingerprint: fingerprint(lease, reason: reason),
                              recovery: recovery(attempt, reason: reason), coverage: coverage(attempt, state: state))
        runtime.lease_builder.completion_manifest(lease, closure: closure)
      end

      def fingerprint(lease, reason:)
        reason ? runtime.worktree.fingerprint_for(lease) : runtime.worktree.verify_reader!(lease.fetch("node"), lease: lease)
      end

      def recovery(attempt, reason:)
        return {"command" => "complete", "findings" => 0} unless reason
        {"command" => "fail", "reason" => reason, "findings" => 1, "failure_id" => failure_id(attempt.fetch("node")), "revision" => attempt.fetch("attempt_id")}
      end

      def failure_id(node) = "node:#{node}"

      # An added node's result is not evidence for an outcome clause.
      def coverage(attempt, state:)
        input = OutcomeCoverage::ImpactAttempt.new(node: attempt.fetch("node"), attempt_id: attempt.fetch("attempt_id"), outputs: [], polarity: "advanced")
        CoverageResult.new(impact: runtime.run_outcomes.build_outcome_impact(input, state: state), disposition: nil)
      end
    end
  end
end
