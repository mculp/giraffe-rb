# frozen_string_literal: true

module PrGraph
  class Coordinator
    class PublicationView
      include Component

      def safe_publication(state, candidate:, verify_blobs:)
        recorded_publication(state, candidate: candidate)
      rescue SystemCallError, ContractError
        raise if verify_blobs
        nil
      end

      # The event may be outside the observer's current page. Pair it with the
      # recorded GitHub response for this candidate without contacting GitHub.
      def recorded_publication(state, candidate:)
        event = state["published"]
        return unless candidate && event && event["candidate_sha"] == candidate
        matches = runtime.artifact_index.current_artifacts(state, family: "publish_manifest", candidate: "current")
        return unless matches.one? && state.dig("attempts", matches.first["attempt_id"], "state") == "closed"
        draft_identity(matches.first, event: event)
      end

      private

      def draft_identity(artifact, event:)
        manifest = runtime.artifact_index.read_structured_artifact!(artifact)
        runtime.pr_ci_contract.validate_publish!(manifest, artifact: artifact, pr: event["pr"], candidate_sha: event["candidate_sha"])
        pr = manifest.fetch("pull_request")
        return unless pr["is_draft"]
        publication_reference(manifest.dig("repository", "name_with_owner"), pr: pr)
      end

      def publication_reference(repo, pr:)
        public_url = "https://github.com/#{repo}/pull/#{pr['number']}"
        pr.slice("number", "head_sha").merge("repository" => repo, "github_com" => pr["url"].casecmp?(public_url))
      end
    end
  end
end
