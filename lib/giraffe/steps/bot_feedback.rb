# frozen_string_literal: true

require_relative "post_publication"
require_relative "../../pr_graph/content/content_scan"
require_relative "build/bot_repairs"

module Giraffe
  module Steps
    # Reconciles automated PR feedback and routes open findings back to Build. A verified fix earns one reply.
    class BotFeedback < PostPublication
      def initialize(sleeper: Kernel.method(:sleep))
        @sleeper = sleeper
      end

      private

      attr_reader :sleeper

      Observation = Data.define(:wake_id, :baseline_at, :previous)
      private_constant :Observation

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
        manifest = decide(build_observation(wake))
        return manifest if %w[clean findings].include?(manifest["overall"])
        raise Error, "automated feedback is #{manifest['overall']}; a person must settle it before the run can go on"
      end

      def build_observation(wake)
        previous = context.previous_artifact("bot_feedback")
        baseline = previous ? previous.fetch("baseline_at") : published.fetch("observed_at")
        Observation.new(wake_id: wake, baseline_at: baseline, previous: previous)
      end

      def decide(observation)
        arguments = reconcile_arguments(observation)
        manifest = wait_for_reviewers(arguments)
        decisions = build_judgment(manifest, previous: observation.previous).decide
        return manifest if decisions.empty?
        context.feedback.reconcile(**arguments.merge(previous: manifest, decisions: {"decisions" => decisions}))
      end

      def wait_for_reviewers(arguments)
        waiter = ReviewerWait.new(context, candidate: candidate, since_at: published.fetch("observed_at"), sleeper: sleeper)
        waiter.wait { context.feedback.reconcile(**arguments) }
      end

      def reconcile_arguments(observation)
        {repo: repo, pr_number: pr_number, candidate_sha: candidate, wake_id: observation.wake_id,
         baseline_at: observation.baseline_at, previous: observation.previous}
      end

      def build_judgment(manifest, previous:)
        Judgment.new(context, manifest: manifest, previous: previous)
      end

      # One reply to each finding for each commit that fixed it, however often the step is run or the bot edits its comment.
      def reply_to_fixed(manifest)
        fixed = manifest["ledger"].select { |entry| entry["decision"] == "fixed" && entry["candidate_sha"] == candidate }
        fixed.each do |entry|
          item = manifest["feedback"].find { |row| row["feedback_id"] == entry["feedback_id"] && row["revision"] == entry["revision"] }
          reply(item) if item && item.dig("author", "classification") == "automated" && item["remote_state"] == "active"
        end
      end

      def reply(item)
        key = effect_key("reply", item["feedback_id"], candidate)
        once(key, intent: {"effect" => "reply", "feedback_id" => item["feedback_id"], "revision" => item["revision"]}) do
          context.feedback.reply_to_feedback(repo: repo, pr_number: pr_number, item: item, body: "Addressed in #{candidate}.", idempotency_key: key)
        end
      end

      def conclude(manifest)
        context.fire_wake(manifest.fetch("wake_id"), kind: "bot")
        open = RepairHandoff.for(manifest)
        Build::BotRepairs.record(context, findings: open)
        manifest.fetch("overall") == "clean" ? finish_clean : send_to_build(open)
      end

      def finish_clean
        clear_queued_repair
        context.finish
      end

      # A gate that turns clean on the candidate it once failed leaves BUILD nothing to repair.
      def clear_queued_repair
        queued = context.run.state.dig("runtime", "post_publication_feedback")
        return unless queued && queued.values_at("node", "candidate_sha") == [context.node, candidate]
        context.checkpoint("post_publication_feedback", value: nil)
        note_cleared_repair
      end

      def note_cleared_repair
        note = "No open bot findings on #{candidate[0, 7]} · queued BUILD repair cleared"
        context.run.coordinator.partial(context.node, attempt_id: context.attempt, note: note)
      end

      def send_to_build(open)
        ids = open.map { |item| item.fetch("feedback_id") }
        fail_red("Automated feedback has findings: #{ids.join(', ')}", cause: ids, evidence: open)
      end
    end
  end
end

require_relative "bot_feedback/finding_text"
require_relative "bot_feedback/review_threads"
require_relative "bot_feedback/precedents"
require_relative "bot_feedback/repair_handoff"
require_relative "bot_feedback/judgment"
require_relative "bot_feedback/error_notice"
require_relative "bot_feedback/reviewer_warning"
require_relative "bot_feedback/reviewer_wait"
require_relative "bot_feedback/resume_recheck"
