# frozen_string_literal: true

module PrGraph
  class Coordinator
    class PinnedWorkflow
      include Component

      def retired_for_run?(node, state:)
        return false unless runtime.run_policy.node_policy(node)["retired"]
        return true unless node == "SELF-REVIEW"

        retired_self_review?(state)
      end

      def retired_self_review?(state)
        builds = runtime.artifact_index.current_artifacts(state, family: "build_manifest")
        return true unless builds.one?

        attempt_id = builds.first.fetch("attempt_id")
        state.dig("attempts", attempt_id, "state") != "closed" ||
          runtime.attempt_index.build_review_output?(attempt_id, state: state)
      end

      # A node added to the graph is skipped for a run that started its successor without it. The
      # successor depends on the node, so only a run recorded before the node existed can do that;
      # it resumes, even mid-attempt, without re-planning.
      private :retired_self_review?

      def introduced_after_run?(node, state:)
        successor = runtime.run_policy.node_policy(node)["introduced_before"]
        return false unless successor

        attempts = state.fetch("attempts").values
        attempts.none? { |attempt| attempt["node"] == node } &&
          attempts.any? { |attempt| attempt["node"] == successor }
      end

      def plan_skipped?(node) = PinnedGraph.skipped?(PinnedGraph.plan_for(runtime.execution_path, runtime.run_id), node)

      def skipped_for_run?(node, state:)
        retired_for_run?(node, state: state) || introduced_after_run?(node, state: state) || plan_skipped?(node)
      end

      def run_dependencies(node, state:)
        plan = PinnedGraph.plan_for(runtime.execution_path, runtime.run_id)
        base_deps = runtime.event_log.contract.fetch("graph").fetch("dependencies")
        deps = PinnedGraph.dependencies(node, base_deps, plan, runtime.policy.fetch("nodes").keys)
        deps.reject { |dependency| retired_for_run?(dependency, state: state) || introduced_after_run?(dependency, state: state) }
      end
    end
  end
end
