# frozen_string_literal: true

module PrGraph
  class Coordinator
    class DeliveryGate
      include Component

      # Check the same live gates DONE admission and completion require.
      def verify_done(candidate = nil)
        runtime.run_lock.with_lock do
          state = runtime.run_state.load_state
          verify_done_gates!(state, candidate: candidate || runtime.artifact_index.current_candidate!(state))
        end
      end

      def verify_done_gates!(state, candidate:)
        error!("DONE candidate is missing") unless candidate
        validate_inputs!(state)
        runtime.pull_request.verify_live_pr!(state)
        runtime.live_ci.verify_live_ci!(state, candidate: candidate) unless runtime.pinned_workflow.skipped_for_run?("CI-WATCH", state: state)
        runtime.live_feedback.verify_live_feedback!(state, candidate: candidate) unless runtime.pinned_workflow.skipped_for_run?("BOT-FEEDBACK", state: state)
      end

      private

      def validate_inputs!(state)
        errors = runtime.artifact_inputs.input_errors("DONE", state: state)
        errors.concat(optional_errors(state))
        error!(errors.join("; ")) if errors.any?
      end

      def optional_errors(state)
        optional_done_nodes.filter_map do |node, family|
          next unless state.fetch("attempts").values.any? { |attempt| attempt["node"] == node }

          "activated optional gate #{node} lacks current evidence" unless current_evidence?(state, family: family)
        end
      end

      def current_evidence?(state, family:)
        artifacts = runtime.artifact_index.current_artifacts(state, family: family, candidate: "current")
        artifacts.one? && runtime.artifact_index.artifact_passes?(artifacts.first, state: state)
      end

      def optional_done_nodes
        runtime.policy.fetch("optional_done_nodes").transform_values { |rules| rules.fetch("artifact_family") }
      end
    end
  end
end
