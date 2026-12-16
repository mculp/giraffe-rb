# frozen_string_literal: true

require_relative "verify/acceptance_audit"
require_relative "verify/checks_cache"
require_relative "verify/failure_identity"
require_relative "verify/regression_proof"
require_relative "verify/screen_gate"
require_relative "verify/spec_audit"

module Giraffe
  module Steps
    class Verify
      def call(context)
        @context = context
        candidate = git.head(worktree)
        git.clean!(worktree)
        saved = context.attempted_artifact("verification")
        saved ? finish_verification(saved) : verify_candidate(candidate)
      end

      private

      attr_reader :context

      def git = context.git
      def worktree = context.worktree
      def run = context.run

      def verify_candidate(candidate)
        audit = AcceptanceAudit.new(context)
        checks = ChecksCache.new(run).fetch_or_run(candidate) { context.read_only_checks(run.config["checks"] + run.config["lint"]) }
        content = {"candidate_sha" => candidate, "checks" => checks}
        save_verification(content, reason: rejection(content, audit: audit), covered: audit.required_outcomes)
      end

      def rejection(content, audit:)
        return "Executable verification failed" unless content.fetch("checks").all? { |check| check["exit_code"].zero? }
        screen = ScreenGate.new(context)
        git.read_only(worktree) { screen_rejection(content, screen: screen) || audit_candidate(content, audit: audit, screen: screen) }
      end

      def screen_rejection(content, screen:)
        result = screen.check(content.fetch("candidate_sha"))
        return unless result
        content["checks"] += result.checks
        content["screenshots"] = result.screenshots
        result.rejection
      end

      def save_verification(content, reason:, covered:)
        content["failures"] = reason ? 1 : 0
        content["reason"] = reason
        context.put("verification", content: content, candidate: content.fetch("candidate_sha"), perspective: "automated_check", covered: covered)
        finish_verification(content)
      end

      def finish_verification(content)
        return context.finish unless content["failures"].positive?
        context.checkpoint("verification_feedback", value: repair_feedback(content))
        run.coordinator.fail(context.node, attempt_id: context.attempt, failure: failure(content))
      end

      # The spec audit already carries the outcomes, and full proofs can outgrow the state.
      def repair_feedback(content)
        content.except("mutation_proofs").merge("answers_seen" => RunState.repair_input_count(run.state))
      end

      # An unchanged candidate after a new fix attempt can still count toward the recurrence stop.
      def failure(content)
        PrGraph::Coordinator::Failure.new(reason: content.fetch("reason"), failure_id: FailureIdentity.for(content),
                                          revision: "#{content.fetch('candidate_sha')}:#{context.attempt}")
      end

      def audit_candidate(content, audit:, screen:)
        candidate = content.fetch("candidate_sha")
        audit.call(content, candidate: candidate) { |output| content["screens"] = screen.rulings(output, shots: content["screenshots"].to_a) }
        screen.rejection(content.fetch("screens")) || audit.rejection(content, candidate: candidate) || prove_candidate(content, candidate: candidate)
      rescue BaselineFailed => error
        error.message
      end

      def prove_candidate(content, candidate:)
        content["spec_audit"], content["mutation_proofs"] = SpecAudit.new(context, candidate: candidate).call
        regression = RegressionProof.new(context).call(candidate)
        content["regression"] = regression if regression
        contract_rejection(content)
      end

      def contract_rejection(content)
        run.coordinator.validate_verification!(content, worktree: worktree)
        nil
      rescue PrGraph::ContractError => error
        error.message
      end
    end
  end
end
