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

        attr_reader :context, :candidate, :since_at, :sleeper, :started_at
        attr_accessor :manifest, :last_missing, :errors

        def poll_until_ready(&observe)
          @started_at = Time.now.utc
          poll_limit.times { |index| (manifest = settled(index + 1, &observe)) && (return manifest) }
          timed_out
        end

        def settled(poll_number)
          context.run.check_cancelled!
          observe_state(yield)
          raise_account_error if errors.any? && !continue?
          return finish(timed_out: []) if unsettled.empty?
          wait_next(poll_number: poll_number)
        end

        def observe_state(observed)
          self.manifest = observed
          self.last_missing = missing_reviewers(observed)
          self.errors = reviewer_errors(observed)
        end

        def unsettled = last_missing - errors.map { |entry| entry["reviewer"] }

        def finish(timed_out:)
          warning.record(timed_out: timed_out, errors: errors)
          manifest
        end

        def timed_out
          return finish(timed_out: unsettled) if continue?
          raise Error, "Bot reviewers (#{last_missing.join(', ')}) still pending after #{poll_limit} checks; resume the run to keep waiting"
        end

        def raise_account_error
          names = errors.map { |entry| entry["reviewer"] }.join(", ")
          raise Error, "Bot reviewer #{names} reported an account or configuration error rather than a PR review; fix it and resume the run"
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

        def reviewer_errors(manifest)
          last_missing.filter_map do |login|
            item = Array(manifest["feedback"]).find { |entry| error_notice?(entry, login: login) }
            {"reviewer" => login, "feedback_id" => item["feedback_id"], "excerpt" => ErrorNotice.excerpt(item)} if item
          end
        end

        def error_notice?(item, login:)
          from?(item, login: login) && fresh_without_commit?(item) && ErrorNotice.match?(item)
        end

        # A review names the commit it read, so one of an earlier head never counts, however late it arrives.
        def reviewed_by?(item, login:)
          return false unless from?(item, login: login)
          item["relevant_sha"] == candidate || (fresh_without_commit?(item) && !ErrorNotice.match?(item))
        end

        def from?(item, login:)
          item["remote_state"] == "active" && item.dig("author", "login").to_s.casecmp?(login)
        end

        # Issue comments, and some bots' reviews, name no commit. Only their time says which head they are about.
        def fresh_without_commit?(item)
          item["relevant_sha"].nil? && item["updated_at"].to_s >= since_at.to_s
        end

        def warning = ReviewerWarning.new(context, candidate: candidate)

        def heartbeat(missing:, poll_number:)
          elapsed = [(Time.now.utc - started_at).round, 0].max
          note = "Bot poll #{poll_number}/#{poll_limit} · waiting on #{missing.join(', ')} · #{elapsed}s elapsed"
          context.run.coordinator.partial(context.node, attempt_id: context.attempt, note: note)
        end

        def continue? = config_value("bot_review_timeout_action") == "continue"
        def reviewers = Array(config_value("bot_reviewers"))
        def poll_interval = config_value("poll_seconds") || INTERVAL
        def timeout_seconds = config_value("bot_review_timeout") || config_value("wait_timeout") || DEFAULT_TIMEOUT
        def poll_limit = [(timeout_seconds / poll_interval.to_f).ceil, 1].max
        def config_value(key) = context.run.respond_to?(:config) ? context.run.config[key] : nil
      end
    end
  end
end
