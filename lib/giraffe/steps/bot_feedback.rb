# frozen_string_literal: true

require_relative "post_publication"
require_relative "../../pr_graph/content/content_scan"
require_relative "build/bot_repairs"

module Giraffe
  module Steps
    # Reconciles automated PR feedback and routes open findings back to Build. Each finding that is settled, by a fix or
    # by a reason not to make one, is answered once.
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
        answer(Answers.new(manifest, candidate: candidate))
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

      # One answer to each finding for each commit that fixed it, and one to each that was declined, however often the
      # step is run or the bot edits its comment.
      def answer(answers)
        answers.all.each do |row|
          reply(row)
          resolve(row) if answers.resolves?(row)
        end
      end

      def reply(row)
        key = effect_key(*row.identity)
        once(key, intent: {"effect" => row.kind}.merge(row.feedback)) do
          context.feedback.reply_to_feedback(repo: repo, pr_number: pr_number, item: row.item, body: row.text, idempotency_key: key)
        end
      end

      def resolve(row)
        once(effect_key("resolve", *row.identity.drop(1)), intent: {"effect" => "resolve"}.merge(row.feedback)) do
          context.feedback.resolve_thread(repo: repo, pr_number: pr_number, item: row.item)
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
require_relative "bot_feedback/answers"
require_relative "bot_feedback/precedents"
require_relative "bot_feedback/repair_handoff"
require_relative "bot_feedback/judgment"
require_relative "bot_feedback/error_notice"
require_relative "bot_feedback/reviewer_warning"
require_relative "bot_feedback/reviewer_wait"
require_relative "bot_feedback/resume_recheck"
