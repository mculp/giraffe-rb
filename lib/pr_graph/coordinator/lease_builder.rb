# frozen_string_literal: true

module PrGraph
  class Coordinator
    class LeaseBuilder
      include Component

      def build_lease(attempt, worktree:, state:)
        validate_worktree!(attempt.node, worktree: worktree)
        lease_fields(attempt, worktree: worktree).merge(lease_inputs(attempt.node, state: state))
      end

      def completion_manifest(lease, closure:)
        identity = lease.slice("coordinator_policy_version", "run_id", "session", "node", "attempt_id", "lease_id")
        identity.merge("state" => closure.state, "initial_fingerprint" => lease["fingerprint"],
                       "final_fingerprint" => closure.final_fingerprint, "recovery" => closure.recovery,
                       "outcome_impact" => closure.coverage.impact, "outcome_disposition" => closure.coverage.disposition)
      end

      private

      def validate_worktree!(node, worktree:)
        rules = runtime.run_policy.node_policy(node)
        error!("#{node} requires --worktree for mutation detection") if rules.fetch("mutation_guard") && worktree.to_s.empty?
      end

      def lease_fields(attempt, worktree:)
        fingerprint = runtime.worktree.git_fingerprint(worktree) if worktree
        {"coordinator_policy_version" => runtime.policy.fetch("coordinator_policy_version"), "run_id" => runtime.run_id,
         "session" => runtime.session, "node" => attempt.node, "attempt_id" => attempt.attempt_id, "lease_id" => SecureRandom.uuid,
         "authority" => authority(attempt.node), "worktree" => worktree && File.realpath(worktree), "fingerprint" => fingerprint}
      end

      def lease_inputs(node, state:)
        {"inputs" => runtime.artifact_inputs.input_artifact_snapshot(node, state: state),
         "failure_batch" => build_failure_batch(node, state: state), "created_at" => Time.now.utc.iso8601(6)}
      end

      def authority(node)
        node == runtime.run_policy.writer_node ? "write" : "read"
      end

      def build_failure_batch(node, state:)
        return nil unless node == runtime.run_policy.writer_node
        return nil unless runtime.attempt_index.latest_done_by_node(state)[node]

        pending = state.dig("failure_queue", "pending")
        candidate = runtime.artifact_index.current_candidate!(state)
        runtime.failure_log.build_batch(pending: pending, candidate_sha: candidate)
      end
    end
  end
end
