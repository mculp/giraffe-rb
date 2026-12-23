# frozen_string_literal: true

module PrGraph
  class Coordinator
    class AdmissionDependencies
      include Component

      def dependency_errors(node, state:, refresh:)
        latest = runtime.attempt_index.latest_done_by_node(state)
        dependencies = runtime.pinned_workflow.run_dependencies(node, state: state)
        errors = incomplete_dependencies(dependencies, latest: latest)
        errors.concat(refresh_errors(node, state: state, previous: latest[node])) if refresh && DELIVERY_REFRESH.key?(node)
        errors + repetition_errors(node, state: state, history: RunHistory.new(latest: latest, dependencies: dependencies), refresh: refresh)
      end

      private

      RunHistory = Data.define(:latest, :dependencies) do
        def unchanged?(node)
          previous = latest[node]
          dependencies.all? { |dependency| latest[dependency] } &&
            dependencies.none? { |dependency| latest[dependency]["done_seq"] > previous["done_seq"] }
        end
      end

      def incomplete_dependencies(dependencies, latest:)
        dependencies.reject { |dependency| latest[dependency] }.map { |missing| "dependency #{missing} is incomplete" }
      end

      def repetition_errors(node, state:, history:, refresh:)
        return [] if refresh && node != runtime.run_policy.writer_node

        redundancy_errors(node, state: state, history: history)
      end

      def refresh_errors(node, state:, previous:)
        evidence = runtime.artifact_index.current_artifacts(state, family: DELIVERY_REFRESH.fetch(node), candidate: "current")
        return [] if previous && evidence.one? && refreshable?(evidence.first, state: state)

        ["#{node} refresh requires current green #{node == 'BOT-FEEDBACK' ? 'feedback' : 'CI'} evidence"]
      end

      # Green evidence, or red bot feedback whose repair no BUILD has claimed: its threads can be settled on GitHub.
      def refreshable?(evidence, state:)
        runtime.artifact_index.artifact_passes?(evidence, state: state) || runtime.failure_queue.recheckable?(evidence, state: state)
      end

      def redundancy_errors(node, state:, history:)
        return [] unless history.latest[node]
        return writer_errors(state) if node == runtime.run_policy.writer_node

        history.unchanged?(node) ? ["#{node} is already current"] : []
      end

      def writer_errors(state)
        state.dig("failure_queue", "pending").empty? ? ["BUILD has no queued failures"] : []
      end
    end
  end
end
