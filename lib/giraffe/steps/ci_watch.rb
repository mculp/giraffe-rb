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

      def wake_kind = "ci"

      def perform
        conclude(context.attempted_artifact("ci_result") || record_result)
      end

      def record_result
        wake = context.wake_id("ci")
        manifest = observe(wake)
        # The artifact contract takes a wake source only once it has fired, so the wake fires before the result is put.
        context.fire_wake(wake, "ci")
        context.put("ci_result", manifest, candidate: candidate, perspective: "external_service", wake_id: wake, covered: context.clause_ids)
        manifest
      end

      def observe(wake)
        MAX_POLLS.times { (manifest = settled(wake)) and return manifest }
        raise Error, "CI was still pending after #{MAX_POLLS} checks; resume the run to keep waiting"
      end

      # The result once it is no longer pending; otherwise waits and answers nil.
      def settled(wake)
        manifest = poll(wake)
        return manifest unless manifest["overall"] == "pending"
        @sleeper.call(INTERVAL)
        nil
      end

      def poll(wake)
        context.run.check_cancelled!
        context.github.reconcile_ci(repo: repo, pr_number: pr_number, candidate_sha: candidate, wake_id: wake)
      end

      def conclude(manifest)
        context.fire_wake(manifest.fetch("wake_id"), "ci")
        return context.finish if manifest.fetch("overall") == "passed"
        failing = failed_checks(manifest)
        checks = failing.map { |check| check.slice("logical_id", "state", "details_url") }
        fail_red("CI failed: #{failing.map { |check| check['logical_id'] }.sort.join(', ')}", failing.map { |check| check.values_at("logical_id", "state") }.sort, evidence: checks)
      end

      def failed_checks(manifest)
        current = manifest.fetch("authoritative_run_ids")
        manifest.fetch("checks").select { |check| current.include?(check["run_id"]) && %w[failed cancelled].include?(check["state"]) }
      end
    end
  end
end
