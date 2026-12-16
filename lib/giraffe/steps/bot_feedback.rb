# frozen_string_literal: true

require_relative "post_publication"

module Giraffe
  module Steps
    # Reconciles automated PR feedback and routes open findings back to Build. A verified fix earns one reply.
    class BotFeedback < PostPublication
      private

      def wake_kind = "bot"

      def perform
        saved = context.attempted_artifact("bot_feedback")
        manifest = saved || record(settle(context.wake_id("bot")))
        reply_to_fixed(manifest)
        conclude(manifest)
      end

      # The artifact contract takes a wake source only once it has fired, so the wake fires before the result is put.
      def record(manifest)
        context.fire_wake(manifest.fetch("wake_id"), kind: "bot")
        context.put("bot_feedback", content: manifest, candidate: candidate, perspective: "external_service", wake_id: manifest.fetch("wake_id"), covered: context.clause_ids)
        manifest
      end

      def settle(wake)
        previous = context.previous_artifact("bot_feedback")
        baseline = previous ? previous.fetch("baseline_at") : published.fetch("observed_at")
        manifest = decide(repo: repo, pr_number: pr_number, candidate_sha: candidate, wake_id: wake, baseline_at: baseline, previous: previous)
        return manifest if %w[clean findings].include?(manifest["overall"])
        raise Error, "automated feedback is #{manifest['overall']}; a person must settle it before the run can go on"
      end

      def decide(**arguments)
        manifest = context.feedback.reconcile(**arguments)
        decisions = Judgment.new(context).decide(manifest, arguments[:previous])
        return manifest if decisions.empty?
        context.feedback.reconcile(**arguments.merge(previous: manifest, decisions: {"decisions" => decisions}))
      end

      # One reply to each feedback identity, however often the step is run.
      def reply_to_fixed(manifest)
        fixed = manifest["ledger"].select { |entry| entry["decision"] == "fixed" && entry["candidate_sha"] == candidate }
        fixed.each do |entry|
          item = manifest["feedback"].find { |row| row["feedback_id"] == entry["feedback_id"] && row["revision"] == entry["revision"] }
          reply(item) if item && item.dig("author", "classification") == "automated" && item["remote_state"] == "active"
        end
      end

      def reply(item)
        key = effect_key("reply", item["feedback_id"], item["revision"])
        once(key, {"effect" => "reply", "feedback_id" => item["feedback_id"], "revision" => item["revision"]}) do
          context.feedback.reply_to_feedback(repo: repo, pr_number: pr_number, item: item, body: "Addressed in #{candidate}.", idempotency_key: key)
        end
      end

      def conclude(manifest)
        context.fire_wake(manifest.fetch("wake_id"), kind: "bot")
        return context.finish if manifest.fetch("overall") == "clean"
        open = Judgment.open_findings(manifest)
        ids = open.map { |item| item.fetch("feedback_id") }
        fail_red("Automated feedback has findings: #{ids.join(', ')}", ids, evidence: open)
      end
    end
  end
end

require_relative "bot_feedback/judgment"
