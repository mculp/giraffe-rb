# frozen_string_literal: true

require_relative "post_publication"

module Giraffe
  module Steps
    # Reconciles automated PR feedback and routes open findings back to Build. Every settled automated comment earns one reply.
    class BotFeedback < PostPublication
      SETTLED = %w[fixed declined not_actionable].freeze

      private

      def wake_kind = "bot"

      def perform
        saved = context.attempted_artifact("bot_feedback")
        manifest = saved || record(settle(context.wake_id("bot")))
        reply_to_feedback(manifest)
        resolve_settled_threads(manifest)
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

      # One reply to each settled automated feedback identity, however often the step is run.
      def reply_to_feedback(manifest)
        manifest["ledger"].select { |entry| SETTLED.include?(entry["decision"]) }.each do |entry|
          item = feedback_item(manifest, entry)
          reply(item, entry) if item && replyable?(item)
        end
      end

      def feedback_item(manifest, entry)
        manifest["feedback"].find { |row| row["feedback_id"] == entry["feedback_id"] && row["revision"] == entry["revision"] }
      end

      def replyable?(item) = item.dig("author", "classification") == "automated" && item["remote_state"] == "active"

      # One resolution per settled automated thread, however often the step is run.
      # A thread with any open finding stays unresolved.
      def resolve_settled_threads(manifest)
        manifest["feedback"].filter_map { |item| item["thread_id"] if replyable?(item) }.uniq.each do |thread_id|
          resolve_item(manifest["feedback"].find { |item| item["thread_id"] == thread_id }) unless open_thread?(manifest, thread_id)
        end
      end

      def open_thread?(manifest, thread_id)
        manifest["feedback"].any? do |item|
          next false unless item["thread_id"] == thread_id && replyable?(item)
          decision = ledger_decision(manifest, item)
          decision.nil? || decision == "finding"
        end
      end

      def ledger_decision(manifest, item)
        entry = manifest["ledger"].find { |row| row["feedback_id"] == item["feedback_id"] && row["revision"] == item["revision"] }
        entry && entry["decision"]
      end

      def reply(item, entry)
        key = effect_key("reply", item["feedback_id"], item["revision"])
        once(key, {"effect" => "reply", "feedback_id" => item["feedback_id"], "revision" => item["revision"]}) do
          context.feedback.reply_to_feedback(repo: repo, pr_number: pr_number, item: item, body: reply_body(entry), idempotency_key: key)
        end
      end

      def reply_body(entry)
        return "Addressed in #{entry['candidate_sha'] || candidate}." if entry["decision"] == "fixed"
        "#{entry['decision'] == 'declined' ? 'Declined' : 'Not actionable'}: #{entry['reason']}"
      end

      def resolve_item(item)
        return unless item && context.feedback.respond_to?(:resolve_review_thread)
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
