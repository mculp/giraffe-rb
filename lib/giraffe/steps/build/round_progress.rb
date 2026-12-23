# frozen_string_literal: true

module Giraffe
  module Steps
    class Build
      # The latest BUILD attempt's review and fix counters. Unit IDs can skip numbers to avoid plan keys.
      class RoundProgress
        KEY = "build_round_progress"
        LIMIT_REASON = "BUILD reached its fix-round limit; the writer remains open for inspection"
        NO_CHANGE_REASON = "BUILD stopped before its fix-round limit: the last fix changed nothing, so the same review would repeat; " \
                           "the writer remains open for inspection"
        # Each leaves a writer that a resume gives another reviewed fix round.
        STOP_REASONS = [LIMIT_REASON, NO_CHANGE_REASON].freeze
        FIELDS = %w[review review_limit fixes].freeze

        def self.read(run, attempt:)
          record = run.state.dig("runtime", KEY)
          return record.slice(*FIELDS) if record && record["attempt_id"] == attempt
          reviews = completed_reviews(run, attempt: attempt)
          {"review" => reviews, "review_limit" => review_limit(run, reviews: reviews)} if reviews.positive?
        end

        def self.completed_reviews(run, attempt:)
          run.state.dig("runtime", "calls").to_h.values.count { |entry| completed_review?(entry, attempt: attempt) }
        end

        def self.completed_review?(entry, attempt:)
          return false unless entry["attempt"] == attempt && entry["role"] == "review"
          output = entry["output"]
          output.is_a?(Hash) && output.fetch("questions", []).empty?
        end

        def self.review_limit(run, reviews:) = [run.config["max_fix_rounds"] + 1, reviews].max

        def initialize(context) = @context = context

        def reviewing(unit:, head:, fixes:, limit:)
          record = current
          review = record.values_at("unit", "head") == [unit, head] ? record["review"] : completed + 1
          save(record.merge("unit" => unit, "head" => head, "review" => review, "review_limit" => [review, limit].max, "fixes" => fixes))
        end

        def fixed(fixes)
          record = current
          save(record.merge("fixes" => fixes)) if record.key?("review")
        end

        private

        attr_reader :context

        def completed = self.class.completed_reviews(context.run, attempt: context.attempt)

        def current
          record = context.runtime[KEY]
          record && record["attempt_id"] == context.attempt ? record : {}
        end

        def save(record)
          updated = record.merge("attempt_id" => context.attempt)
          context.checkpoint(KEY, value: updated) unless current == updated
        end
      end
    end
  end
end
