# frozen_string_literal: true

module PrGraph
  class Coordinator
    class AddedNodeRepair
      include Component

      # Native added nodes retain their own attempt and emit a native repair edge to BUILD.
      def fail_added_node(node, worktree:, repair:)
        content = repair.fetch("content")
        record = runtime.attempt_admission.open_added_node(node, worktree: worktree)
        attempt = Attempt.new(node: node, attempt_id: record.fetch("attempt_id"))
        put_added_node_artifact(attempt, content: content, covered: repair.fetch("covered"))
        runtime.attempt_failure.fail(node, attempt_id: attempt.attempt_id, failure: build_failure(attempt, repair: repair, content: content))
      end

      private

      def build_failure(attempt, repair:, content:)
        Failure.new(reason: content.fetch("reason"), failure_id: repair.fetch("failure_id"), revision: "#{content.fetch('candidate_sha')}:#{attempt.attempt_id}")
      end

      def put_added_node_artifact(attempt, content:, covered:)
        return if existing_verification?(attempt)

        metadata = added_node_artifact_meta(attempt, content: content, covered: covered)
        runtime.artifact_storage.put_artifact(metadata, content: JSON.generate(content))
      end

      def existing_verification?(attempt)
        state = runtime.run_view.snapshot
        artifacts = runtime.artifact_index.current_artifacts(state, family: "verification")
        artifacts.any? { |artifact| artifact["attempt_id"] == attempt.attempt_id }
      end

      def added_node_artifact_meta(attempt, content:, covered:)
        sha = content.fetch("candidate_sha")
        {"family" => "verification", "node" => attempt.node, "attempt_id" => attempt.attempt_id, "producer" => "giraffe-harness",
         "input_sha" => sha, "candidate_sha" => sha, "content_type" => "application/json", "wake_id" => nil,
         "perspective" => "automated_check", "covered_outcomes" => covered}
      end
    end
  end
end
