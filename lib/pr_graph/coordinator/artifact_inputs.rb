# frozen_string_literal: true

module PrGraph
  class Coordinator
    class ArtifactInputs
      include Component

      def input_errors(node, state:)
        runtime.run_policy.node_policy(node).fetch("inputs").filter_map { |rule| input_error(rule, state: state) }
      end

      def input_artifact_snapshot(node, state:)
        rules = runtime.run_policy.node_policy(node).fetch("inputs")
        rules.flat_map { |rule| artifact_snapshot(rule, state: state) }.sort_by { |artifact| [artifact.fetch("family"), artifact.fetch("artifact_id")] }
      end

      def validate_lease_inputs!(node, lease:, state:)
        current = input_artifact_snapshot(node, state: state)
        error!("input artifact set changed while #{node} was running") unless lease.fetch("inputs") == current
      end

      private

      def artifact_snapshot(rule, state:)
        artifacts_for(rule, state: state).map do |artifact|
          artifact.slice("artifact_id", "family", "input_sha", "candidate_sha", "content_sha256")
        end
      end

      def artifacts_for(rule, state:)
        runtime.artifact_index.current_artifacts(state, family: rule.fetch("family"), candidate: rule.fetch("candidate"))
      end

      def input_error(rule, state:)
        return if skipped_producers?(rule, state: state)

        artifacts = artifacts_for(rule, state: state)
        return "missing current input artifact #{rule['family']}" if artifacts.empty?
        return "conflicting current input artifacts for #{rule['family']}" if artifacts.length != 1
        "input artifact #{rule['family']} is not green" if failed_input?(artifacts.first, rule: rule, state: state)
      end

      def skipped_producers?(rule, state:)
        producers = runtime.artifact_log.contract.fetch("families").fetch(rule.fetch("family")).fetch("nodes")
        producers.all? { |producer| runtime.pinned_workflow.skipped_for_run?(producer, state: state) }
      end

      def failed_input?(artifact, rule:, state:)
        (rule.fetch("pass_required", false) || artifact["node"] == "SELF-REVIEW") && !runtime.artifact_index.artifact_passes?(artifact, state: state)
      end
    end
  end
end
