# frozen_string_literal: true

module Giraffe
  module Steps
    class BotFeedback
      # Records that bot reviewers timed out or reported account errors, without touching the feedback manifest.
      class ReviewerWarning
        def initialize(context, candidate:)
          @context, @candidate = context, candidate
        end

        def record(timed_out:, errors:)
          return if timed_out.empty? && errors.empty?
          context.checkpoint("bot_feedback_warnings", value: value(timed_out: timed_out, errors: errors))
          context.run.coordinator.partial(context.node, attempt_id: context.attempt, note: note(timed_out: timed_out, errors: errors))
        end

        private

        attr_reader :context, :candidate

        def value(timed_out:, errors:)
          {"attempt_id" => context.attempt, "candidate_sha" => candidate, "timed_out_bot_reviewers" => timed_out, "reviewer_errors" => errors}
        end

        def note(timed_out:, errors:)
          parts = []
          parts << "timed out waiting on #{timed_out.join(', ')}" unless timed_out.empty?
          parts << "account or configuration error from #{errors.map { |e| e['reviewer'] }.join(', ')}" unless errors.empty?
          "Bot review warning · #{parts.join(' · ')} · continuing without a review"
        end
      end
    end
  end
end
