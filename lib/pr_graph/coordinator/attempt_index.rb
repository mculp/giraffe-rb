# frozen_string_literal: true

module PrGraph
  class Coordinator
    class AttemptIndex
      include Component

      def open_for(node, state:)
        open_attempts(state).find { |attempt| attempt["node"] == node }
      end

      def open_attempts(state)
        state.fetch("attempts").values.select { |attempt| attempt["state"] == "open" }
      end

      def latest_done_by_node(state)
        state.fetch("attempts").values.each_with_object({}) do |attempt, latest|
          index_closed(attempt, state: state, latest: latest)
        end
      end

      def require_open_attempt!(state, node:, attempt_id:)
        runtime.run_policy.node_policy(node)
        attempt = state.fetch("attempts")[attempt_id]
        error!("unknown attempt #{attempt_id}") unless attempt
        validate_open!(attempt, node: node, attempt_id: attempt_id)
        attempt
      end

      def build_review_output?(attempt_id, state:)
        state.fetch("artifacts").any? do |artifact|
          artifact["attempt_id"] == attempt_id && artifact["family"] == "self_review"
        end
      end

      private

      def index_closed(attempt, state:, latest:)
        return unless attempt["state"] == "closed"
        return if state.dig("manifests", attempt["attempt_id"], "result", "state") == "deferred"

        current = latest[attempt["node"]]
        latest[attempt["node"]] = attempt if !current || attempt.fetch("done_seq") > current.fetch("done_seq")
      end

      def validate_open!(attempt, node:, attempt_id:)
        error!("attempt #{attempt_id} belongs to #{attempt['node']}, not #{node}") unless attempt["node"] == node
        error!("attempt #{attempt_id} is already closed") unless attempt["state"] == "open"
      end
    end
  end
end
