# frozen_string_literal: true

module PrGraph
  class Coordinator
    class LiveFeedback
      include Component

      def verify_live_feedback!(state, candidate:)
        publish, expected = recorded_manifests(state)
        validate_live!(publish, expected: expected, candidate: candidate)
      rescue ContractError => e
        error!("could not verify live automated feedback: #{e.message}") unless e.is_a?(CoordinatorError)
        raise
      end

      private

      def validate_live!(publish, expected:, candidate:)
        live = reconcile(publish, expected: expected, candidate: candidate)
        validate_identity!(live, expected: expected)
        check_live_feedback!(live)
        validate_threads!(publish, live: live)
      end

      def recorded_manifests(state)
        publish = runtime.artifact_index.current_artifacts(state, family: "publish_manifest", candidate: "current")
        feedback = runtime.artifact_index.current_artifacts(state, family: "bot_feedback", candidate: "current")
        error!("live feedback reconciliation requires one publish and one bot feedback artifact") unless publish.one? && feedback.one?
        [runtime.artifact_index.read_structured_artifact!(publish.first), clean_feedback(feedback.first)]
      end

      def clean_feedback(artifact)
        expected = runtime.artifact_index.read_structured_artifact!(artifact)
        runtime.feedback_contract.validate!(expected, artifact: artifact, expected_pass: true)
        expected
      end

      def reconcile(publish, expected:, candidate:)
        runtime.feedback_adapter.reconcile(repo: publish.dig("repository", "name_with_owner"),
                                            pr_number: publish.dig("pull_request", "number"), candidate_sha: candidate,
                                            wake_id: expected.fetch("wake_id"), baseline_at: expected.fetch("baseline_at"), previous: expected)
      end

      def validate_identity!(live, expected:)
        fields = %w[author_policy_version baseline_at repository_id pull_request_id pr_number candidate_sha wake_id]
        changed = fields.select { |field| live[field] != expected[field] }
        error!("live feedback identity changed: #{changed.join(', ')}") if changed.any?
      end

      def check_live_feedback!(live)
        overall = live.fetch("overall")
        return if overall == "clean"
        message = "live automated feedback is #{overall}, not clean"
        raise DeliveryGateChanged.for("BOT-FEEDBACK", message: message) if %w[pending findings].include?(overall)
        error!(message)
      end

      def validate_threads!(publish, live:)
        open_threads = open_automated_threads(publish, live: live)
        return if open_threads.empty?

        named = open_threads.map { |thread| "#{thread.fetch('path', nil) || '(no path)'} (comment #{thread['comment_id']})" }
        error!("unresolved automated review thread(s): #{named.join(', ')}")
      end

      # Automated threads can be resolved, outdated, or declined by a processing ledger decision.
      def open_automated_threads(publish, live:)
        declined = declined_comments(live)
        threads = runtime.feedback_adapter.review_threads(repo: publish.dig("repository", "name_with_owner"), pr_number: publish.dig("pull_request", "number"))
        threads.select { |thread| open_thread?(thread, declined: declined) }
      end

      def declined_comments(live)
        decisions = live.fetch("ledger").to_h { |entry| [feedback_id(entry), entry.fetch("decision")] }
        live.fetch("feedback").filter_map { |item| item["remote_id"] if decisions[feedback_id(item)] == "declined" }
      end

      def feedback_id(entry)
        [entry.fetch("feedback_id"), entry.fetch("revision")]
      end

      def open_thread?(thread, declined:)
        thread.dig("author", "classification") == "automated" && !thread["is_resolved"] &&
          !thread["is_outdated"] && !declined.include?(thread["comment_id"])
      end
    end
  end
end
