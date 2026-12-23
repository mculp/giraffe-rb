# frozen_string_literal: true

require_relative "../proof_concurrency"
require_relative "verify/acceptance_audit"
require_relative "verify/candidate_checks"
require_relative "verify/checks_cache"
require_relative "verify/failure_identity"
require_relative "verify/regression_proof"
require_relative "verify/screen_gate"
require_relative "verify/spec_audit"
require_relative "verify/spec_audit_repair"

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

      attr_reader :context, :concurrency, :screen_result

      def git = context.git
      def worktree = context.worktree
      def run = context.run

      def verify_candidate(candidate)
        @screen_result, @concurrency = nil, ProofConcurrency.resolve(config: run.config)
        audit = AcceptanceAudit.new(context)
        checks = ChecksCache.new(run).fetch_or_run(candidate) { CandidateChecks.new(context, concurrency: concurrency).call }
        content = {"candidate_sha" => candidate, "checks" => checks}
        save_verification(content, reason: rejection(content, audit: audit), covered: audit.required_outcomes)
      end

      def rejection(content, audit:)
        return "Executable verification failed" unless content.fetch("checks").all? { |check| check["exit_code"].zero? }
        screen = ScreenGate.new(context)
        git.read_only(worktree) { screen_rejection(content, screen: screen) || audit_candidate(content, audit: audit, screen: screen) }
      end

      def screen_rejection(content, screen:)
        @screen_result = screen.check(content.fetch("candidate_sha"))
        return unless screen_result
        apply_screen_result(content, result: screen_result)
        screen_result.rejection
      end

      def apply_screen_result(content, result:)
        content["checks"] += result.checks
        content["screenshots"] = result.screenshots unless result.screenshots.empty? && result.checks.empty?
        content["screen_check_provenance"] = result.provenance if result.provenance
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
        base = content.except("mutation_proofs").merge("answers_seen" => RunState.repair_input_count(run.state))
        repairs = SpecAuditRepair.new(worktree: worktree).for(content)
        repairs.empty? ? base : base.merge("spec_audit_repairs" => repairs)
      end

      # An unchanged candidate after a new fix attempt can still count toward the recurrence stop.
      def failure(content)
        PrGraph::Coordinator::Failure.new(reason: content.fetch("reason"), failure_id: FailureIdentity.for(content),
                                          revision: "#{content.fetch('candidate_sha')}:#{context.attempt}")
      end

      # The spec audit's model call may run beside the acceptance audit's, but its answer counts only once that one passes.
      def audit_candidate(content, audit:, screen:)
        spec_audit = SpecAudit.new(context, candidate: content.fetch("candidate_sha"), concurrency: concurrency)
        spec_audit.alongside { acceptance_rejection(content, audit: audit, screen: screen) || prove_candidate(content, spec_audit: spec_audit) }
      rescue BaselineFailed => error
        error.message
      end

      def acceptance_rejection(content, audit:, screen:)
        candidate = content.fetch("candidate_sha")
        audit.call(content, candidate: candidate) { |output| content["screens"] = screen.rulings(output, shots: content["screenshots"].to_a) }
        screen_or_audit_rejection(content, audit: audit, screen: screen, candidate: candidate)
      end

      def screen_or_audit_rejection(content, audit:, screen:, candidate:)
        if (bad = screen.rejection(content.fetch("screens"))) then return bad end
        record_passed_screens(screen, candidate: candidate, content: content)
        if (bad = audit.rejection(content, candidate: candidate)) then return bad end
        screen.record_human_look_passed(candidate)
        nil
      end

      def record_passed_screens(screen, candidate:, content:)
        return unless screen_result && screen_result.provenance.nil?
        screen.record_passed(candidate, checks: screen_result.checks, screenshots: content["screenshots"].to_a)
      end

      def prove_candidate(content, spec_audit:)
        content["spec_audit"], content["mutation_proofs"] = spec_audit.call
        proof = RegressionProof.new(context, candidate_baselines: spec_audit.candidate_baselines, concurrency: concurrency)
        regression = proof.call(content.fetch("candidate_sha"))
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
