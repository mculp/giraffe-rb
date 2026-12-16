# frozen_string_literal: true

module PrGraph
  class Coordinator
    class PublishCompletion
      include Component

      def validate!(node, evidence:, publication:)
        return validate_publish!(evidence, publication: publication) if node == "PUBLISH"

        error!("--pr and --candidate-sha are valid only for PUBLISH") if publication && (publication.pr || publication.candidate_sha)
      end

      private

      def validate_publish!(evidence, publication:)
        validate_identity!(publication, candidate: evidence.candidate)
        publish = runtime.artifact_index.output_by_family!(evidence.outputs, family: "publish_manifest")
        manifest = runtime.artifact_index.read_structured_artifact!(publish)
        runtime.pr_ci_contract.validate_publish!(manifest, artifact: publish, pr: publication.pr, candidate_sha: publication.candidate_sha)
      end

      def validate_identity!(publication, candidate:)
        error!("PUBLISH completion requires --pr") unless publication&.pr.to_i.positive?
        error!("PUBLISH completion requires --candidate-sha") unless publication.candidate_sha
        error!("PUBLISH candidate does not match current BUILD") unless publication.candidate_sha == candidate
      end
    end
  end
end
