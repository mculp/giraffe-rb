# frozen_string_literal: true

module PrGraph
  class Coordinator
    class FailureQueue
      include Component

      # The gate whose findings can be settled outside the run, by resolving review threads, with no new candidate.
      RECHECKED_NODE = "BOT-FEEDBACK"

      def project_failure_queue(state, failure_projection:)
        findings = failure_projection.fetch("findings")
        validate_evidence!(findings, state: state)
        index = build_batch_index(findings)
        build_batches(state, index: index)
        queue_projection(failure_projection, pending: unsettled(index.pending, state: state), index: index)
      end

      # Whether every queued failure came from the gate that produced this bot feedback evidence.
      def recheckable?(evidence, state:)
        pending = state.dig("failure_queue", "pending")
        evidence["node"] == RECHECKED_NODE && pending.any? && pending.all? { |finding| finding["source_node"] == RECHECKED_NODE }
      end

      private

      # A finding leaves the queue when a later attempt of its gate passes on the same candidate.
      def unsettled(pending, state:)
        pending.reject { |finding| finding["source_node"] == RECHECKED_NODE && passed_again?(finding, state: state) }
      end

      def passed_again?(finding, state:)
        reported = state.dig("attempts", finding["source_attempt_id"], "done_seq")
        reported && state.fetch("artifacts").any? do |artifact|
          artifact.values_at("family", "candidate_sha") == ["bot_feedback", finding["candidate_sha"]] &&
            state.dig("attempts", artifact["attempt_id"], "start_seq") > reported && runtime.artifact_index.artifact_passes?(artifact, state: state)
        end
      end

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

      def queue_projection(projection, pending:, index:)
        {"findings" => projection.fetch("findings"), "pending" => pending, "processing" => index.processing,
         "processed" => index.processed}.merge(stop_projection(projection))
      end

      def stop_projection(projection)
        %w[stops active_stops resumes cleared_batch_ids stopped].to_h { |key| [key, projection.fetch(key)] }
      end
    end
  end
end
