# frozen_string_literal: true

module PrGraph
  class Coordinator
    class LeaseRead
      include Component

      def load_attempt_manifests!(attempts)
        attempts.each_with_object({}) do |(id, attempt), manifests|
          manifests[id] = read_attempt(id, attempt: attempt) if attempt["label"] == "pg-#{attempt['node']}"
        end
      end

      def read_lease!(attempt_id)
        path = runtime.manifest_path(attempt_id, kind: "lease")
        error!("missing persisted coordinator lease for #{attempt_id}") unless File.file?(path)
        lease = parse_json!(path, label: "coordinator lease")
        error!("coordinator lease identity mismatch") unless run_identity?(lease) && lease["attempt_id"] == attempt_id
        lease
      end

      private

      def read_attempt(id, attempt:)
        lease = read_manifest_json!(runtime.manifest_path(id, kind: "lease"), label: "coordinator lease")
        validate_lease!(lease, attempt: attempt)
        result = read_result(id, attempt: attempt)
        validate_result!(result, attempt: attempt, lease: lease) if result
        {"lease" => lease, "result" => result}
      end

      def read_result(id, attempt:)
        path = runtime.manifest_path(id, kind: "result")
        result = read_manifest_json!(path, label: "coordinator result") if File.file?(path)
        error!("completed attempt #{id} is missing its result manifest") if attempt["state"] == "closed" && !result
        error!("interrupted result #{id} is missing exact recovery arguments") if attempt["state"] == "open" && result && !result["recovery"]
        result
      end

      def validate_lease!(lease, attempt:)
        id = attempt.fetch("attempt_id")
        error!("coordinator lease identity mismatch for #{id}") unless lease_identity?(lease, attempt: attempt)
        error!("coordinator lease authority mismatch for #{id}") unless lease["authority"] == expected_authority(attempt)
        error!("coordinator lease inputs are missing") unless lease["inputs"].is_a?(Array)
        validate_lease_worktree!(lease, node: attempt["node"])
      end

      def lease_identity?(lease, attempt:)
        attempt_identity?(lease, attempt: attempt) && lease["lease_id"].is_a?(String) && lease["lease_id"].match?(EventLog::UUID)
      end

      def validate_lease_worktree!(lease, node:)
        return unless runtime.run_policy.node_policy(node).fetch("mutation_guard")

        error!("protected attempt lease is missing worktree state") unless lease["worktree"].is_a?(String) && lease["fingerprint"].is_a?(Hash)
      end

      def expected_authority(attempt)
        attempt["node"] == runtime.run_policy.writer_node ? "write" : "read"
      end

      def validate_result!(result, attempt:, lease:)
        id = attempt.fetch("attempt_id")
        error!("coordinator result identity mismatch for #{id}") unless result_identity?(result, attempt: attempt, lease: lease)
        runtime.result_recovery.validate_result_recovery!(result, attempt_id: id)
      end

      def result_identity?(result, attempt:, lease:)
        attempt_identity?(result, attempt: attempt) && result["lease_id"] == lease["lease_id"] &&
          %w[completed failed mutation_violation deferred].include?(result["state"])
      end

      def attempt_identity?(manifest, attempt:)
        manifest["coordinator_policy_version"] == runtime.policy.fetch("coordinator_policy_version") &&
          run_identity?(manifest) && manifest["node"] == attempt["node"] && manifest["attempt_id"] == attempt["attempt_id"]
      end

      def run_identity?(manifest)
        manifest["run_id"] == runtime.run_id && manifest["session"] == runtime.session
      end

      def read_manifest_json!(path, label:)
        error!("missing #{label} at #{path}") unless File.file?(path)
        parse_json!(path, label: label)
      end

      def parse_json!(path, label:)
        JSON.parse(File.read(path))
      rescue JSON::ParserError => e
        error!("corrupt #{label}: #{e.message}")
      end
    end
  end
end
