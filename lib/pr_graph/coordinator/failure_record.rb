# frozen_string_literal: true

module PrGraph
  class Coordinator
    class FailureRecord
      include Component

      Evidence = Data.define(:lease, :fingerprint, :outputs, :candidate) do
        def changed?
          lease["fingerprint"] && lease["fingerprint"] != fingerprint
        end
      end

      def initialize(runtime, closing:, failure:)
        @runtime = runtime
        @closing = closing
        @failure = failure
      end

      def fail(cancel_live_wakes:)
        retired = closing.retired_wakes(cancel: cancel_live_wakes)
        validate_repair!
        evidence = verified_evidence
        impact = closing.persisted_result&.fetch("outcome_impact", nil) || build_impact(evidence)
        record(evidence, impact: impact, retired: retired)
      end

      private

      attr_reader :runtime, :closing, :failure

      def validate_repair!
        persisted = closing.persisted_result
        if persisted && persisted.dig("recovery", "command") != "fail"
          error!("attempt #{closing.attempt_id} has a persisted non-failure result")
        end
        runtime.repair_budget.validate_repair!(closing.node, state: closing.state, findings: failure.findings)
      end

      def verified_evidence
        lease = closing.validated_lease
        fingerprint = runtime.worktree.fingerprint_for(lease)
        candidate = runtime.artifact_index.current_candidate!(closing.state)
        outputs = verified_outputs(fingerprint)
        Evidence.new(lease: lease, fingerprint: fingerprint, outputs: outputs, candidate: candidate)
      end

      def verified_outputs(fingerprint)
        expectation = OutputExpectation.new(head_sha: fingerprint && fingerprint["head"], replay_legacy_build: false)
        outputs = closing.outputs(expectation)
        runtime.content_gate.validate_content_contract!(closing.node, outputs: outputs, state: closing.state, review: Review.new(pass: false, worktree: nil))
        outputs
      end

      def build_impact(evidence)
        input = OutcomeCoverage::ImpactAttempt.new(node: closing.node, attempt_id: closing.attempt_id, outputs: evidence.outputs, polarity: "contradicted")
        runtime.run_outcomes.build_outcome_impact(input, state: closing.state)
      end

      def record(evidence, impact:, retired:)
        links = closing.lifecycle(evidence.outputs, candidate: evidence.candidate)
        reason = failure_reason(evidence)
        finding = runtime.failure_events.record_finding(closing, evidence: evidence, failure: failure, reason: reason)
        manifest = result_manifest(evidence, impact: impact, reason: reason)
        persist_failure(manifest, links: links, retired: retired, finding: finding)
      end

      def persist_failure(manifest, links:, retired:, finding:)
        reason = manifest.fetch("recovery").fetch("reason")
        payloads = runtime.failure_events.payloads(closing, failure: failure, reason: reason)
        closing.persist!(manifest)
        runtime.artifact_storage.emit_artifact_links(links)
        {"events" => runtime.emit_many(retired + payloads), "failure" => finding}
      end

      def failure_reason(evidence)
        evidence.changed? ? "#{failure.reason}; unauthorized worktree mutation detected" : failure.reason
      end

      def result_manifest(evidence, impact:, reason:)
        status = evidence.changed? ? "mutation_violation" : "failed"
        coverage = CoverageResult.new(impact: impact, disposition: nil)
        recovery = runtime.failure_events.recovery(failure, reason: reason)
        closure = Closure.new(state: status, final_fingerprint: evidence.fingerprint, recovery: recovery, coverage: coverage)
        runtime.lease_builder.completion_manifest(evidence.lease, closure: closure)
      end
    end
  end
end
