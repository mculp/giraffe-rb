# frozen_string_literal: true

require_relative "post_publication"

module Giraffe
  module Steps
    # Waits for the candidate's checks on GitHub and records what they said, bound to the head they ran on. Green
    # moves on. Red fails along the graph's CI-WATCH to BUILD edge, with the failing checks as the evidence.
    class CiWatch < PostPublication
      INTERVAL = 30
      MAX_POLLS = 120

      def initialize(sleeper: Kernel.method(:sleep))
        @sleeper = sleeper
      end

      private

      attr_reader :sleeper, :started_at

      def wake_kind = "ci"

      def perform
        conclude(context.attempted_artifact("ci_result") || record_result)
      end

      def record_result
        wake = context.wake_id("ci")
        manifest = observe(wake)
        # The artifact contract takes a wake source only once it has fired, so the wake fires before the result is put.
        context.fire_wake(wake, kind: "ci")
        context.put("ci_result", content: manifest, candidate: candidate, perspective: "external_service", wake_id: wake, covered: context.clause_ids)
        manifest
      end

      def observe(wake)
        @started_at = Time.now.utc
        MAX_POLLS.times { |index| (manifest = settled(wake, poll_number: index + 1)) and return manifest }
        raise Error, "CI was still pending after #{MAX_POLLS} checks; resume the run to keep waiting"
      end

      # The result once it is no longer pending; otherwise emits a heartbeat, waits, and answers nil.
      def settled(wake, poll_number:)
        manifest = poll(wake)
        return manifest unless manifest["overall"] == "pending"
        heartbeat(manifest, poll_number: poll_number)
        sleeper.call(INTERVAL)
        nil
      end

      def heartbeat(manifest, poll_number:)
        progress = ci_progress(manifest, poll_number: poll_number)
        context.checkpoint("ci_watch_progress", value: progress.merge("attempt_id" => context.attempt))
        context.run.coordinator.partial(context.node, attempt_id: context.attempt, note: heartbeat_note(progress))
      end

      def ci_progress(manifest, poll_number:)
        counts = check_counts(manifest)
        elapsed = [(Time.now.utc - started_at).round, 0].max
        observed = manifest["observed_at"]
        counts.merge("polls" => poll_number, "max_polls" => MAX_POLLS, "elapsed_seconds" => elapsed,
                     "observed_at" => observed || Time.now.utc.iso8601)
      end

      def check_counts(manifest)
        checks = authoritative_checks(manifest)
        {"passed" => checks.count { |c| c["state"] == "passed" }, "pending" => checks.count { |c| c["state"] == "pending" },
         "failed" => checks.count { |c| %w[failed cancelled].include?(c["state"]) }}
      end

      def authoritative_checks(manifest)
        current = Array(manifest["authoritative_run_ids"])
        checks = Array(manifest["checks"])
        current.empty? ? checks : checks.select { |check| current.include?(check["run_id"]) }
      end

      def heartbeat_note(progress)
        "Poll #{progress['polls']}/#{progress['max_polls']} · #{progress['passed']} passed, #{progress['pending']} pending, #{progress['failed']} failed · #{progress['elapsed_seconds']}s elapsed"
      end

      def poll(wake)
        context.run.check_cancelled!
        context.github.reconcile_ci(repo: repo, pr_number: pr_number, candidate_sha: candidate, wake_id: wake)
      end

      def conclude(manifest)
        context.fire_wake(manifest.fetch("wake_id"), kind: "ci")
        return context.finish if manifest.fetch("overall") == "passed"
        failing = failed_checks(manifest)
        checks = failing.map { |check| check.slice("logical_id", "state", "details_url") }
        fail_red("CI failed: #{failing.map { |check| check['logical_id'] }.sort.join(', ')}", cause: failing.map { |check| check.values_at("logical_id", "state") }.sort, evidence: checks)
      end

      def failed_checks(manifest)
        current = manifest.fetch("authoritative_run_ids")
        manifest.fetch("checks").select { |check| current.include?(check["run_id"]) && %w[failed cancelled].include?(check["state"]) }
      end
    end
  end
end
