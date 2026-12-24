# frozen_string_literal: true

module PrGraph
  class Coordinator
    class AttemptAdmission
      include Component

      def start(node, worktree: nil, refresh: false)
        runtime.run_lock.with_lock do
          state = runtime.run_state.load_state
          admit!(node, state: state, refresh: refresh)
          open_attempt(node, state: state, worktree: worktree)
        end
      end

      # Records that +attempt+ began and returns its lease. A core stage gets here through #start, which admits it first; a
      # node a workflow added was admitted by Workflows::Admission.
      def open(attempt, state:, worktree:)
        iteration = next_iteration(attempt.node, state: state)
        runtime.lease_builder.build_lease(attempt, worktree: worktree, state: state).tap { |lease| persist_and_start(lease, iteration: iteration) }
      end

      private

      def admit!(node, state:, refresh:)
        errors = runtime.admission_rules.start_errors(node, state: state, refresh: refresh)
        error!(errors.join("; ")) if errors.any?
        check_workflow!(node, state: state)
        admit_done!(state) if node == "DONE"
      end

      def admit_done!(state)
        error!(AdmissionRules::OPEN_AT_DONE) if runtime.attempt_index.open_attempts(state).any?
        runtime.delivery_gate.verify_done_gates!(state, candidate: runtime.artifact_index.current_candidate!(state))
      end

      def open_attempt(node, state:, worktree:)
        release_added_nodes(node, state: state)
        attempt = Attempt.new(node: node, attempt_id: SecureRandom.uuid)
        iteration = next_iteration(node, state: state)
        start_receipt(open(attempt, state: state, worktree: worktree), iteration: iteration)
      end

      # A new BUILD replaces the candidate, so whatever an added node was still deciding about it is over.
      def release_added_nodes(node, state:)
        runtime.added_node_attempts.retire(state, reason: "BUILD began a new candidate") if node == runtime.run_policy.writer_node
      end

      def persist_and_start(lease, iteration:)
        path = runtime.manifest_path(lease.fetch("attempt_id"), kind: "lease")
        runtime.write_manifest!(path, manifest: lease)
        emit_with_cleanup(lease, path: path, iteration: iteration)
      end

      def emit_with_cleanup(lease, path:, iteration:)
        runtime.emit(start_payload(lease, iteration: iteration))
      rescue StandardError
        runtime.manifest_files.cleanup_manifest(path, manifest: lease)
        raise
      end

      def next_iteration(node, state:)
        state.fetch("attempts").values.count { |attempt| attempt["node"] == node } + 1
      end

      def start_payload(lease, iteration:)
        node = lease.fetch("node")
        {"e" => "node", "node" => node, "phase" => "start", "attempt_id" => lease.fetch("attempt_id"),
         "iteration" => iteration, "label" => "pg-#{node}"}
      end

      def start_receipt(lease, iteration:)
        lease.slice("node", "attempt_id", "lease_id", "authority", "worktree").merge("iteration" => iteration)
      end

      def check_workflow!(node, state:)
        journal = runtime.execution_path.delete_suffix(".jsonl") + ".state.jsonl"
        return unless File.exist?(journal) || File.symlink?(journal)

        require_relative "../../giraffe/workflows/admission"
        Giraffe::Workflows::Admission.check!(journal, id: runtime.run_id, stage: node, graph: state) { |message| error!(message) }
      end
    end
  end
end
