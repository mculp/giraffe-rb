# frozen_string_literal: true

module PrGraph
  class Coordinator
    class ArtifactIndex
      include Component

      def current_artifacts(state, family:, candidate: "any")
        artifacts = state.fetch("artifacts").select { |artifact| artifact["status"] == "current" && artifact["family"] == family }
        return artifacts unless candidate == "current"

        sha = current_candidate!(state)
        artifacts.select { |artifact| artifact["candidate_sha"] == sha }
      end

      def artifact_passes?(artifact, state:)
        return false unless state.dig("attempts", artifact["attempt_id"], "state") == "closed"

        outcomes = state.fetch("outcomes").fetch(artifact["attempt_id"], [])
        outcomes.length == 1 && outcomes.first["pass"] == true
      end

      def current_candidate(state)
        manifests = current_artifacts(state, family: "build_manifest")
        manifests.one? ? manifests.first["candidate_sha"] : nil
      end

      def current_candidate!(state)
        current_candidate(state) || error!("current BUILD candidate is missing or conflicting")
      end

      def output_by_family!(outputs, family:)
        output = outputs.find { |artifact| artifact["family"] == family }
        output || error!("missing #{family} output")
      end

      def read_structured_artifact!(artifact)
        runtime.outcome_contract.read_artifact!(artifact, artifact_path: runtime.artifact_path)
      end
    end
  end
end
