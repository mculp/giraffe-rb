# frozen_string_literal: true

module PrGraph
  class Coordinator
    class LiveCi
      include Component

      def verify_live_ci!(state, candidate:)
        publish, expected = recorded_manifests(state)
        check_live_ci!(expected, live: reconcile(publish, expected: expected, candidate: candidate))
      rescue ContractError => e
        error!("could not verify live CI state: #{e.message}") unless e.is_a?(CoordinatorError)
        raise
      end

      private

      def recorded_manifests(state)
        publish = runtime.artifact_index.current_artifacts(state, family: "publish_manifest", candidate: "current")
        ci = runtime.artifact_index.current_artifacts(state, family: "ci_result", candidate: "current")
        error!("live CI reconciliation requires one publish and one CI artifact") unless publish.one? && ci.one?
        [runtime.artifact_index.read_structured_artifact!(publish.first), passing_ci(ci.first)]
      end

      def passing_ci(artifact)
        expected = runtime.artifact_index.read_structured_artifact!(artifact)
        runtime.pr_ci_contract.validate_ci!(expected, artifact: artifact, expected_pass: true)
        expected
      end

      def reconcile(publish, expected:, candidate:)
        runtime.pr_ci_adapter.reconcile_ci(repo: publish.dig("repository", "name_with_owner"),
                                           pr_number: publish.dig("pull_request", "number"), candidate_sha: candidate, wake_id: expected.fetch("wake_id"))
      end

      def check_live_ci!(expected, live:)
        fields = %w[repository_id pull_request_id pr_number candidate_sha]
        changed = fields.select { |field| live[field] != expected[field] }
        error!("live CI identity changed: #{changed.join(', ')}") if changed.any?
        raise DeliveryGateChanged.for("CI-WATCH", message: "live CI is #{live['overall']}, not passed") unless live["overall"] == "passed"
        raise DeliveryGateChanged.for("CI-WATCH", message: "live CI identity changed: authoritative_run_ids") unless live["authoritative_run_ids"] == expected["authoritative_run_ids"]
      end
    end
  end
end
