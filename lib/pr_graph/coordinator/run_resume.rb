# frozen_string_literal: true

module PrGraph
  class Coordinator
    class RunResume
      include Component

      def resume(worktree: nil, offline: false)
        runtime.run_lock.with_lock { resume_projection(runtime.run_state.load_state, worktree: worktree, offline: offline) }
      end

      def check(worktree: nil, offline: false)
        runtime.run_lock.with_lock do
          state = runtime.run_state.load_state
          validate_resumable!(state)
          resume_projection(state, worktree: worktree, offline: offline)
        end
      end

      def resume_projection(state, worktree:, offline:)
        runtime.resume_worktree.validate_open_reader_worktrees!(state)
        runnable, blocked = runtime.admission_rules.runnable_nodes(state)
        base = resume_state(state, runnable: runnable, blocked: blocked)
        base.merge(recovery_sections(state, worktree: worktree, offline: offline))
      end

      private

      def validate_resumable!(state)
        validate_armed_wakes!(state)
        validate_progress!(state)
      end

      def validate_armed_wakes!(state)
        lost = runtime.attempt_index.open_attempts(state).select { |attempt| missing_armed_wake?(attempt, state: state) }
        error!("open gate(s) have no armed wake source: #{lost.map { |attempt| attempt['node'] }.join(', ')}") if lost.any?
      end

      def missing_armed_wake?(attempt, state:)
        return false unless runtime.run_policy.node_policy(attempt["node"]).fetch("wait_node")

        state.fetch("wakes").values.none? { |wake| wake["attempt_id"] == attempt["attempt_id"] && wake["state"] == "armed" }
      end

      def validate_progress!(state)
        runnable, = runtime.admission_rules.runnable_nodes(state)
        return if state.fetch("terminal") || runnable.any? || runtime.attempt_index.open_attempts(state).any?

        error!(runtime.failure_resumes.recurring_failure_stop(state) || "run is stalled: no runnable node, open attempt, or terminal DONE")
      end

      def resume_state(state, runnable:, blocked:)
        {"run_id" => runtime.run_id, "session" => runtime.session, "terminal" => state.fetch("terminal"),
         "current_candidate" => runtime.artifact_index.current_candidate(state), "open_attempts" => runtime.attempt_index.open_attempts(state),
         "runnable" => runnable, "blocked" => blocked, "live_wakes" => runtime.attempt_signals.live_wakes(state),
         "failure_queue" => failure_summary(state), "outcome_coverage" => state.fetch("outcome_coverage")}
      end

      def failure_summary(state)
        state.fetch("failure_queue").slice("pending", "processing", "processed", "stops", "active_stops", "resumes", "cleared_batch_ids", "stopped")
      end

      def recovery_sections(state, worktree:, offline:)
        {"recovery" => {"partial_results" => partial_results(state)},
         "git" => runtime.resume_worktree.resume_git_projection(state, explicit_worktree: worktree),
         "external" => runtime.pull_request.resume_external_projection(state, offline: offline)}
      end

      def partial_results(state)
        runtime.attempt_index.open_attempts(state).filter_map do |attempt|
          result = state.dig("manifests", attempt.fetch("attempt_id"), "result")
          partial_result(attempt, result: result) if result
        end
      end

      def partial_result(attempt, result:)
        {"attempt_id" => attempt.fetch("attempt_id"), "node" => attempt.fetch("node"),
         "result_state" => result.fetch("state"), "retry" => result["recovery"]}
      end
    end
  end
end
