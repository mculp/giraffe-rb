# frozen_string_literal: true

module Giraffe
  module Steps
    class BotFeedback
      # Polls automated PR feedback until every configured bot reviewer has posted activity for the current candidate.
      class ReviewerWait
        INTERVAL = 30
        DEFAULT_TIMEOUT = 300

        def initialize(context, candidate:, since_at:, sleeper: Kernel.method(:sleep))
          @context, @candidate, @since_at, @sleeper = context, candidate, since_at, sleeper
        end

        def wait(&observe)
          return observe.call if reviewers.empty?
          poll_until_ready(&observe)
        end

        private

        attr_reader :context, :candidate, :since_at, :sleeper, :started_at, :last_missing

        def poll_until_ready(&observe)
          @started_at = Time.now.utc
          missing = reviewers
          poll_limit.times { |index| (manifest = settled(index + 1, &observe)) ? (return manifest) : (missing = last_missing) }
          raise Error, "Bot reviewers (#{missing.join(', ')}) still pending after #{poll_limit} checks; resume the run to keep waiting"
        end

        def settled(poll_number)
          context.run.check_cancelled!
          manifest = yield
          return manifest if (@last_missing = missing_reviewers(manifest)).empty?
          wait_next(poll_number: poll_number)
        end

        def wait_next(poll_number:)
          heartbeat(missing: last_missing, poll_number: poll_number)
          sleeper.call(poll_interval)
          nil
        end

        def missing_reviewers(manifest)
          items = Array(manifest["feedback"])
          reviewers.reject { |login| items.any? { |item| reviewed_by?(item, login: login) } }
        end

        def reviewed_by?(item, login:)
          return false unless item["remote_state"] == "active"
          return false unless item.dig("author", "login").to_s.casecmp?(login)
          item["relevant_sha"] == candidate || fresh_issue_comment?(item)
        end

        def fresh_issue_comment?(item)
          item["kind"] == "issue_comment" && item["updated_at"].to_s >= since_at.to_s
        end

        def heartbeat(missing:, poll_number:)
          elapsed = [(Time.now.utc - started_at).round, 0].max
          note = "Bot poll #{poll_number}/#{poll_limit} · waiting on #{missing.join(', ')} · #{elapsed}s elapsed"
          context.run.coordinator.partial(context.node, attempt_id: context.attempt, note: note)
        end

        def reviewers = Array(config_value("bot_reviewers"))
        def poll_interval = config_value("poll_seconds") || INTERVAL
        def timeout_seconds = config_value("bot_review_timeout") || config_value("wait_timeout") || DEFAULT_TIMEOUT
        def poll_limit = [(timeout_seconds / poll_interval.to_f).ceil, 1].max
        def config_value(key) = context.run.respond_to?(:config) ? context.run.config[key] : nil
      end
    end
  end
end
