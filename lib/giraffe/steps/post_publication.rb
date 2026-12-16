# frozen_string_literal: true

require "digest"
require "json"
require "time"
require_relative "../errors"
require_relative "../../../scripts/pr_ci_contract"
require_relative "../workflows/conditions"

module Giraffe
  module Steps
    # What every step after Publish shares. Before it does anything outside the harness it reads the pull request back
    # from GitHub, and it goes on only when that is the one Publish recorded: open, the same identity, and on the
    # candidate. Otherwise the mismatch is recorded for the run's view and the step raises, which pauses the run.
    #
    # An outside effect (a deployment, a reply, a description edit) is made through #once. It saves what it means to do,
    # keyed by what it is done for, before it does it, and saves the result after. Run again, the step finds the
    # result and adopts it, so a rerun or a replay after an interruption cannot make the same effect twice.
    class PostPublication
      def call(context)
        @context = context
        @candidate = context.artifact_record("build_manifest").fetch("candidate_sha")
        @published = context.artifact("publish_manifest")
        @live = reconcile!
        perform
      end

      # Replay of an interrupted attempt: only the read-only check, so that a result saved for a head the pull request
      # has left is not completed. The saved effect records and artifacts are what the replay then completes from; no
      # effect is made here.
      def confirm(context)
        @context = context
        @candidate = context.artifact_record("build_manifest").fetch("candidate_sha")
        @published = context.artifact("publish_manifest")
        @live = reconcile!
      end

      private

      attr_reader :context, :candidate, :published, :live

      # A waiting step keeps its wake armed when it stops, so that the open attempt is a state the graph accepts.
      def wake_kind = nil

      def perform = raise(NotImplementedError, "#{self.class} must say what it does")

      def reconcile!
        live = context.github.reconcile_pr(repo: repo, pr_number: pr_number)
        problems = mismatches(live)
        return resolved(live) if problems.empty?
        stop_on_mismatch(live, problems)
      end

      def stop_on_mismatch(live, problems)
        context.run.checkpoint_entry("mismatches", key: context.node, value: mismatch_record(live, problems))
        context.wake_id(wake_kind) if wake_kind
        raise Error, "#{context.node} stopped before any outside action: #{problems.join('; ')}"
      end

      def mismatch_record(live, problems)
        {"candidate_sha" => candidate, "problems" => problems,
         "live_head_sha" => live.dig("pull_request", "head_sha"), "live_state" => live.dig("pull_request", "state")}
      end

      # A pull request that matches again clears what an earlier read of it recorded for this step.
      def resolved(live)
        held = context.run.state.fetch("runtime").fetch("mismatches", {})
        context.run.checkpoint("mismatches", value: held.except(context.node)) if held.key?(context.node)
        live
      end

      def mismatches(live)
        pr = live.fetch("pull_request")
        errors = PrGraph::PrCiContract.identity_errors(published, live: live)
        [("the pull request is #{pr['state']}, not open" unless pr["state"] == "open"),
         ("the pull request identity changed (#{errors.join(', ')})" if errors.any?),
         ("the pull request head #{pr['head_sha']} is not the candidate #{candidate}" unless pr["head_sha"] == candidate)].compact
      end

      # Saves the intent, makes the effect, saves its result. A step that comes back finds the result and uses it. One
      # that finds only the intent was interrupted in the effect, so it makes it again with the same key, which the
      # service answers with what it already made.
      def once(key, intent)
        record = context.effect(key)
        return record.fetch("result") if record && record["status"] == "done"
        intent = {"candidate_sha" => candidate, "pull_request_id" => published.dig("pull_request", "id")}.merge(intent)
        context.record_effect(key, record: intent.merge("status" => "intended")) unless record
        done(key, record || intent, yield)
      end

      def done(key, record, result)
        context.record_effect(key, record: record.merge("status" => "done", "result" => result))
        result
      end

      def effect_key(kind, *identity) = [kind, published.dig("pull_request", "id"), *identity].join(":")

      def conditions = @conditions ||= Workflows::Conditions.new(run: context.run, services: context.services)

      # A conditional step that was started without its prerequisite does nothing: the skip is recorded instead.
      def prerequisite_met?
        reason = conditions.skip_reason(context.node, context: context)
        return true unless reason
        raise Error, "#{context.node} cannot run: #{reason.fetch('reason')}"
      end

      def common_fields(status)
        {"schema_version" => 1, "candidate_sha" => candidate, "observed_at" => Time.now.utc.iso8601(6), "pr_number" => pr_number, "status" => status}
      end

      def fail_red(reason, cause, evidence: cause)
        digest = Digest::SHA256.hexdigest(JSON.generate(cause))[0, 16]
        context.checkpoint("post_publication_feedback", value: {"node" => context.node, "candidate_sha" => candidate, "reason" => reason, "evidence" => evidence})
        failure = PrGraph::Coordinator::Failure.new(reason: reason, failure_id: "#{context.node.downcase}:#{digest}", revision: "#{candidate}:#{context.attempt}")
        context.run.coordinator.fail(context.node, attempt_id: context.attempt, failure: failure)
      end

      def repo = published.dig("repository", "name_with_owner")
      def pr_number = published.dig("pull_request", "number")
      def worktree = context.worktree
    end
  end
end
