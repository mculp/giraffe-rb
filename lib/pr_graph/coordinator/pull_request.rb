# frozen_string_literal: true

module PrGraph
  class Coordinator
    class PullRequest
      include Component

      def resume_external_projection(state, offline:)
        published = state.fetch("published")
        return {"mode" => offline ? "offline" : "live", "pr" => {"state" => "not_published"}} unless published
        return {"mode" => "offline", "pr" => {"state" => "not_refreshed", "number" => published["pr"]}} if offline

        live_projection(state, number: published["pr"])
      end

      # The PR may be a draft or marked ready by a person. The coordinator never changes that state.
      def verify_live_pr!(state)
        error!("DONE requires a published PR") unless state.fetch("published")
        validate_current_pr!(state)
      rescue ContractError => e
        error!("could not verify live PR state: #{e.message}") unless e.is_a?(CoordinatorError)
        raise
      end

      private

      def validate_current_pr!(state)
        expected, live = reconcile_pr_identity!(state)
        validate_live_pr!(live, expected: expected, state: state)
      end

      def live_projection(state, number:)
        expected, live = reconcile_pr_identity!(state)
        {"mode" => "live", "pr" => available_pr(number, expected: expected, live: live)}
      rescue ContractError => e
        {"mode" => "live", "pr" => {"state" => "unavailable", "number" => number, "error" => e.message}}
      end

      def available_pr(number, expected:, live:)
        {"state" => "available", "number" => number, "id" => live.dig("pull_request", "id"),
         "repository_id" => live.dig("repository", "id"), "identity_matches" => PrCiContract.identity_errors(expected, live: live).empty?,
         "is_draft" => live.dig("pull_request", "is_draft"), "head_sha" => live.dig("pull_request", "head_sha"),
         "lifecycle" => live.dig("pull_request", "state")}
      end

      def validate_live_pr!(live, expected:, state:)
        errors = PrCiContract.identity_errors(expected, live: live)
        error!("live PR identity changed: #{errors.join(', ')}") if errors.any?
        pr = live.fetch("pull_request")
        error!("DONE requires the PR to remain open") unless pr["state"] == "open"
        error!("live PR head does not match current candidate") unless pr["head_sha"] == runtime.artifact_index.current_candidate!(state)
      end

      def reconcile_pr_identity!(state)
        manifests = runtime.artifact_index.current_artifacts(state, family: "publish_manifest", candidate: "current")
        error!("PR reconciliation requires one current publish manifest") unless manifests.one?
        artifact = manifests.first
        expected = runtime.artifact_index.read_structured_artifact!(artifact)
        [expected, fetch_live(expected, artifact: artifact)]
      end

      def fetch_live(expected, artifact:)
        runtime.pr_ci_contract.validate_publish!(expected, artifact: artifact)
        runtime.pr_ci_adapter.reconcile_pr(repo: expected.dig("repository", "name_with_owner"), pr_number: expected.dig("pull_request", "number"))
      end
    end
  end
end
