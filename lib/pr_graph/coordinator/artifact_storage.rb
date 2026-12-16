# frozen_string_literal: true

module PrGraph
  class Coordinator
    class ArtifactStorage
      include Component

      # Saving is irreversible, so validate while the author can still replace the proposed content.
      def put_artifact(metadata, content:, replaces: nil, reason: nil)
        error!("artifact metadata must be a JSON object") unless metadata.is_a?(Hash)
        submission = Submission.new(metadata: metadata, content: content, replaces: replaces, reason: reason)
        runtime.run_lock.with_lock { save_artifact(submission) }
      end

      # Recovers outputs saved before duplicate families were refused.
      def supersede_duplicate(node, attempt_id:, replacement:)
        error!("supersede needs a reason") if replacement.reason.to_s.strip.empty?
        runtime.run_lock.with_lock { supersede_saved(node, attempt_id: attempt_id, replacement: replacement) }
      end

      def emit_artifact_links(payloads)
        return if payloads.empty?

        runtime.artifact_log.emit_many(runtime.artifact_path, execution_path: runtime.execution_path,
                                       run_id: runtime.run_id, session: runtime.session, payloads: payloads)
      end

      private

      Submission = Data.define(:metadata, :content, :replaces, :reason) do
        def attempt_id = metadata["attempt_id"]
        def family = metadata["family"]
      end

      def save_artifact(submission)
        state = runtime.run_state.load_state
        check_artifact(submission)
        validate_submission!(submission, state: state)
        event = store_artifact(submission)
        record_replacement(event, submission: submission)
      end

      def check_artifact(submission)
        runtime.artifact_log.check(runtime.artifact_path, execution_path: runtime.execution_path,
                                   run_id: runtime.run_id, session: runtime.session, metadata: submission.metadata, content: submission.content)
      end

      def validate_submission!(submission, state:)
        open = state.dig("attempts", submission.attempt_id, "state") == "open"
        error!("replace requires an open attempt") if submission.replaces && !open
        return unless open

        validate_current_outputs!(submission, state: state)
        runtime.content_preflight.preflight_content!(submission.metadata, content: submission.content, state: state)
      end

      def validate_current_outputs!(submission, state:)
        existing = runtime.artifact_index.current_artifacts(state, family: submission.family).filter_map do |artifact|
          artifact.fetch("artifact_id") if artifact["attempt_id"] == submission.attempt_id
        end
        return validate_replacement!(submission, existing: existing) if submission.replaces

        refuse_duplicate!(submission, existing: existing) if existing.any?
      end

      def validate_replacement!(submission, existing:)
        error!("#{submission.replaces} is not the current #{submission.family} of attempt #{submission.attempt_id}") unless existing.include?(submission.replaces)
        error!("replace needs a reason") if submission.reason.to_s.strip.empty?
      end

      def refuse_duplicate!(submission, existing:)
        error!("attempt #{submission.attempt_id} already has current #{submission.family} #{existing.join(', ')}; save the correction with " \
               "artifacts.rb replace <session> #{existing.first} <metadata> <content> --reason TEXT")
      end

      def store_artifact(submission)
        runtime.artifact_log.store(runtime.artifact_path, execution_path: runtime.execution_path,
                                   run_id: runtime.run_id, session: runtime.session, metadata: submission.metadata, content: submission.content)
      end

      def record_replacement(event, submission:)
        emit_supersession(event.fetch("artifact_id"), stale: submission.replaces, reason: submission.reason) if submission.replaces
        event
      end

      def emit_supersession(id, stale:, reason:)
        link = runtime.artifact_lineage.artifact_link("supersedes", source: id, target: stale, reason: reason)
        emit_artifact_links([link])
      end

      def supersede_saved(node, attempt_id:, replacement:)
        state = runtime.run_state.load_state
        runtime.attempt_index.require_open_attempt!(state, node: node, attempt_id: attempt_id)
        runtime.artifact_replacement.validate!(replacement, state: state, attempt_id: attempt_id)
        emit_supersession(replacement.replacement, stale: replacement.stale, reason: replacement.reason)
        {"superseded" => replacement.stale, "by" => replacement.replacement}
      end
    end
  end
end
