# frozen_string_literal: true

module PrGraph
  class Coordinator
    class VerificationPreflight
      include Component

      def validate!(doc, metadata:, state:, clauses:)
        candidate = metadata["candidate_sha"]
        validate_audit!(doc, candidate: candidate, state: state, clauses: clauses) if doc.key?("ac_audit")
        validate_spec!(doc, metadata: metadata, state: state) if doc.key?("spec_audit")
        validate_regression!(doc, metadata: metadata, state: state) if doc.key?("regression")
      end

      private

      def validate_audit!(doc, candidate:, state:, clauses:)
        scope = runtime.plan_gate.investigation_scope(state)
        runtime.ac_audit_contract.validate_shape!(doc, clause_ids: clauses, candidate_sha: candidate, scope: scope)
      end

      def validate_spec!(doc, metadata:, state:)
        worktree = runtime.lease_read.read_lease!(metadata["attempt_id"])["worktree"]
        base = runtime.verification_gate.spec_audit_base(state)
        candidate = metadata["candidate_sha"]
        paths = worktree && base && SpecAuditContract.changed_spec_paths(worktree, base_sha: base, candidate: candidate)
        runtime.spec_audit_contract.validate_shape!(doc, candidate_sha: candidate, base_sha: base, spec_paths: paths)
      end

      def validate_regression!(doc, metadata:, state:)
        artifacts = runtime.artifact_index.current_artifacts(state, family: "repro_report")
        return unless artifacts.one?

        report = runtime.artifact_index.read_structured_artifact!(artifacts.first)
        worktree = runtime.lease_read.read_lease!(metadata["attempt_id"])["worktree"]
        verify_regression!(report, doc: doc, candidate: metadata["candidate_sha"], worktree: worktree)
      end

      def verify_regression!(report, doc:, candidate:, worktree:)
        return unless report["status"] == "reproduced" && worktree

        changed = runtime.worktree.changed_paths(worktree, base: report.fetch("base_sha"), candidate: candidate)
        runtime.repro_contract.validate_regression_shape!(report, verification: doc, candidate_sha: candidate, changed_paths: changed)
      end
    end
  end
end
