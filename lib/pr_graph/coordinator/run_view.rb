# frozen_string_literal: true

module PrGraph
  class Coordinator
    class RunView
      include Component

      # A validated local snapshot for the harness and Store.
      def snapshot
        runtime.run_lock.with_lock { runtime.run_state.load_state }
      end

      def read_view
        runtime.run_lock.with_lock do
          state = runtime.run_state.load_state
          view_with_publication(state, projection: offline_projection(state))
        end
      end

      def recorded_projection(state, verify_blobs: true)
        runnable, blocked = runtime.admission_rules.runnable_nodes(state)
        projection = base_projection(state).merge("runnable" => runnable, "blocked" => blocked)
        publication = runtime.publication_view.safe_publication(state, candidate: projection["current_candidate"], verify_blobs: verify_blobs)
        {"state" => state, "projection" => projection, "publication" => publication}
      end

      private

      def base_projection(state)
        {"current_candidate" => runtime.artifact_index.current_candidate(state), "terminal" => state.fetch("terminal")}
      end

      def offline_projection(state)
        runtime.run_resume.resume_projection(state, worktree: nil, offline: true)
      rescue CoordinatorError => error
        # The UI can explain a paused mutation violation without granting transitions.
        base_projection(state).merge("runnable" => [], "blocked" => blocked_nodes(error), "validation_error" => error.message)
      end

      def blocked_nodes(error)
        runtime.policy.fetch("nodes").keys.to_h { |node| [node, [error.message]] }
      end

      def view_with_publication(state, projection:)
        publication = runtime.publication_view.recorded_publication(state, candidate: projection["current_candidate"])
        {"state" => state, "projection" => projection, "publication" => publication}
      end
    end
  end
end
