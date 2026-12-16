# frozen_string_literal: true

require_relative "post_publication"

module Giraffe
  module Steps
    # Reconciles automated PR feedback and routes open findings back to Build. A verified fix earns one reply.
    class BotFeedback < PostPublication
      private

      def wake_kind = "bot"

      ADDRESSED = %w[fixed declined not_actionable].freeze

      def perform
        saved = context.attempted_artifact("bot_feedback")
        manifest = saved || record(settle(context.wake_id("bot")))
        answer_automated(manifest)
        conclude(manifest)
      end

      # The artifact contract takes a wake source only once it has fired, so the wake fires before the result is put.
      def record(manifest)
        context.fire_wake(manifest.fetch("wake_id"), "bot")
        context.put("bot_feedback", manifest, candidate: candidate, perspective: "external_service", wake_id: manifest.fetch("wake_id"), covered: context.clause_ids)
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

      # One reply and, for review threads, a resolution for each automated finding this candidate addresses,
      # however often the step is run. Fixed, declined and not_actionable decisions are all answered.
      def answer_automated(manifest)
        assessed(manifest).each { |entry| answer(manifest, entry) }
      end

      def assessed(manifest)
        manifest["ledger"].select do |entry|
          ADDRESSED.include?(entry["decision"]) && (entry["decision"] != "fixed" || entry["candidate_sha"] == candidate)
        end
      end

      def answer(manifest, entry)
        item = manifest["feedback"].find { |row| row["feedback_id"] == entry["feedback_id"] && row["revision"] == entry["revision"] }
        return unless item && item.dig("author", "classification") == "automated" && item["remote_state"] == "active"
        reply(item, entry)
        resolve(item) if item["thread_id"]
      end

      def reply(item, entry)
        key = effect_key("reply", item["feedback_id"], item["revision"])
        once(key, {"effect" => "reply", "feedback_id" => item["feedback_id"], "revision" => item["revision"]}) do
          context.feedback.reply_to_feedback(repo: repo, pr_number: pr_number, item: item,
                                             body: reply_body(entry), idempotency_key: key)
        end
      end

      def reply_body(entry)
        return "Addressed in #{candidate}." if entry["decision"] == "fixed"
        label = entry["decision"] == "declined" ? "Declined" : "Not actionable"
        "#{label}: #{entry['reason']}"
      end

      def resolve(item)
        return unless context.feedback.respond_to?(:resolve_review_thread)
        context.feedback.resolve_review_thread(repo: repo, pr_number: pr_number, thread_id: item["thread_id"])
      end

      def conclude(manifest)
        context.fire_wake(manifest.fetch("wake_id"), "bot")
        return context.finish if manifest.fetch("overall") == "clean"
        open = Judgment.open_findings(manifest)
        ids = open.map { |item| item.fetch("feedback_id") }
        fail_red("Automated feedback has findings: #{ids.join(', ')}", ids, evidence: open)
      end
    end
  end
end

require_relative "bot_feedback/judgment"
