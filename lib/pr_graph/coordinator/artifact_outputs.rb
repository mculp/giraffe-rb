# frozen_string_literal: true

module PrGraph
  class Coordinator
    class ArtifactOutputs
      include Component

      def require_outputs!(node, attempt_id:, state:, expectation:)
        rules = runtime.run_policy.node_policy(node).fetch("outputs")
        rules = rules.reject { |rule| rule["family"] == "self_review" } if expectation.replay_legacy_build
        attempt = Attempt.new(node: node, attempt_id: attempt_id)
        rules.map { |rule| validated_output(rule, attempt: attempt, state: state, expectation: expectation) }
      end

      private

      def validated_output(rule, attempt:, state:, expectation:)
        artifact = output_for(rule, attempt: attempt, state: state)
        runtime.lineage_contract.validate_artifact!(artifact)
        expected = expected_candidate(rule, state: state, expectation: expectation)
        error!("#{rule['family']} candidate does not match #{rule['candidate']}") if expected && artifact["candidate_sha"] != expected
        artifact
      end

      def output_for(rule, attempt:, state:)
        outputs = runtime.artifact_index.current_artifacts(state, family: rule["family"])
        artifacts = outputs.select { |artifact| artifact["attempt_id"] == attempt.attempt_id }
        error!("#{attempt.node} attempt requires one current #{rule['family']} output") unless artifacts.one?
        artifacts.first
      end

      def expected_candidate(rule, state:, expectation:)
        case rule.fetch("candidate")
        when "head" then expectation.head_sha
        when "current" then runtime.artifact_index.current_candidate!(state)
        end
      end
    end
  end
end
