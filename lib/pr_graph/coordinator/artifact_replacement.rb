# frozen_string_literal: true

module PrGraph
  class Coordinator
    class ArtifactReplacement
      include Component

      def validate!(replacement, state:, attempt_id:)
        artifacts = state.fetch("artifacts").to_h { |artifact| [artifact.fetch("artifact_id"), artifact] }
        old = artifacts.fetch(replacement.stale) { error!("unknown artifact #{replacement.stale}") }
        newer = artifacts.fetch(replacement.replacement) { error!("unknown artifact #{replacement.replacement}") }
        error!("an artifact cannot supersede itself") if replacement.stale == replacement.replacement
        validate_pair!(old, newer: newer, attempt_id: attempt_id)
      end

      private

      def validate_pair!(old, newer:, attempt_id:)
        [old, newer].each { |artifact| validate_current!(artifact, attempt_id: attempt_id) }
        error!("#{old['artifact_id']} and #{newer['artifact_id']} are different families") unless old["family"] == newer["family"]
        error!("the replacement must be the newer artifact") unless newer.fetch("seq") > old.fetch("seq")
      end

      def validate_current!(artifact, attempt_id:)
        error!("#{artifact['artifact_id']} is not current") unless artifact["status"] == "current"
        error!("#{artifact['artifact_id']} belongs to another attempt") unless artifact["attempt_id"] == attempt_id
      end
    end
  end
end
