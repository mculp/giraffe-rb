# frozen_string_literal: true

module PrGraph
  class Coordinator
    class VerificationGate
      include Component

      def validate_verification!(verification, worktree:)
        runtime.run_lock.with_lock { validate_verification(verification, state: runtime.run_state.load_state, worktree: worktree) }
      end

      def validate_verification(verification, state:, worktree:)
        validate_ac_audit!(verification, state: state)
        validate_spec_audit!(verification, state: state, worktree: worktree)
        validate_regression!(verification, state: state, worktree: worktree)
      end

      # REPRODUCE fixes the audit base. Runs predating it use the commit WORKTREE started from.
      def spec_audit_base(state)
        repro = runtime.artifact_index.current_artifacts(state, family: "repro_report")
        return runtime.artifact_index.read_structured_artifact!(repro.first)["base_sha"] if repro.one?

        worktree = runtime.artifact_index.current_artifacts(state, family: "worktree_manifest")
        worktree.first["input_sha"] if worktree.one?
      end

      private

      def validate_ac_audit!(verification, state:)
        triage = runtime.artifact_index.current_artifacts(state, family: "triage_brief")
        error!("VERIFY requires exactly one current triage_brief") unless triage.one?
        register = runtime.outcome_contract.validate_register!(runtime.artifact_index.read_structured_artifact!(triage.first))
        candidate = runtime.artifact_index.current_candidate!(state)
        runtime.ac_audit_contract.validate!(verification, clause_ids: register.fetch("clause_ids"), candidate_sha: candidate, scope: runtime.plan_gate.investigation_scope(state))
      end

      def validate_spec_audit!(verification, state:, worktree:)
        error!("VERIFY spec_audit needs the attempt's worktree") unless worktree
        base = spec_audit_base(state)
        error!("VERIFY spec_audit needs a current repro_report or worktree_manifest to derive the base") unless base
        candidate = runtime.artifact_index.current_candidate!(state)
        validate_spec_paths!(verification, base: base, candidate: candidate, worktree: worktree)
      end

      def validate_spec_paths!(verification, base:, candidate:, worktree:)
        paths = SpecAuditContract.changed_spec_paths(worktree, base_sha: base, candidate: candidate)
        runtime.spec_audit_contract.validate!(verification, candidate_sha: candidate, base_sha: base, spec_paths: paths)
      end

      def validate_regression!(verification, state:, worktree:)
        return unless runtime.plan_gate.reproduction_required?(state)

        report = required_repro(state)
        return unless report.fetch("status") == "reproduced"

        prove_regression!(report, verification: verification, candidate: runtime.artifact_index.current_candidate!(state), worktree: worktree)
      end

      def required_repro(state)
        repro = runtime.artifact_index.current_artifacts(state, family: "repro_report")
        error!("VERIFY requires exactly one current repro_report") unless repro.one?
        runtime.artifact_index.read_structured_artifact!(repro.first)
      end

      def prove_regression!(report, verification:, candidate:, worktree:)
        changed = runtime.worktree.changed_paths(worktree, base: report.fetch("base_sha"), candidate: candidate)
        runtime.repro_contract.validate_regression!(report, verification: verification, candidate_sha: candidate, changed_paths: changed)
      end
    end
  end
end
