# frozen_string_literal: true

module PrGraph
  class Coordinator
    class FailureQueue
      include Component

      def project_failure_queue(state, failure_projection:)
        findings = failure_projection.fetch("findings")
        validate_evidence!(findings, state: state)
        index = build_batch_index(findings)
        build_batches(state, index: index)
        queue_projection(failure_projection, index: index)
      end

      private

      def build_batch_index(findings)
        FailureBatchIndex.new(runtime, findings: findings)
      end

      def validate_evidence!(findings, state:)
        artifacts = state.fetch("artifacts").to_h { |artifact| [artifact.fetch("artifact_id"), artifact] }
        findings.each do |finding|
          finding.fetch("artifact_ids").each { |id| validate_finding_artifact!(id, finding: finding, artifacts: artifacts) }
        end
      end

      def validate_finding_artifact!(id, finding:, artifacts:)
        artifact = artifacts[id]
        error!("failure references unknown evidence artifact #{id}") unless artifact
        validate_evidence_identity!(artifact, finding: finding)
        error!("failure evidence candidate does not match the finding") unless artifact["candidate_sha"] == finding["candidate_sha"]
      end

      def validate_evidence_identity!(artifact, finding:)
        return if artifact["attempt_id"] == finding["source_attempt_id"] && artifact["node"] == finding["source_node"]

        error!("failure evidence does not belong to its source attempt")
      end

      def build_batches(state, index:)
        writer = runtime.run_policy.writer_node
        state.fetch("attempts").each_value do |attempt|
          next unless attempt["node"] == writer

          index.add(attempt, batch: state.dig("manifests", attempt.fetch("attempt_id"), "lease", "failure_batch"))
        end
      end

      def queue_projection(projection, index:)
        {"findings" => projection.fetch("findings"), "pending" => index.pending, "processing" => index.processing,
         "processed" => index.processed}.merge(stop_projection(projection))
      end

      def stop_projection(projection)
        %w[stops active_stops resumes cleared_batch_ids stopped].to_h { |key| [key, projection.fetch(key)] }
      end
    end
  end
end
