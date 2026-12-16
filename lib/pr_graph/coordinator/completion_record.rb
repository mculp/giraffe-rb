# frozen_string_literal: true

module PrGraph
  class Coordinator
    class CompletionRecord
      include Component

      Evidence = Data.define(:lease, :fingerprint, :outputs, :candidate)

      def initialize(runtime, closing:, completion:)
        @runtime = runtime
        @closing = closing
        @completion = completion
      end

      def complete
        retired = closing.retired_wakes(cancel: completion.cancel_live_wakes)
        evidence = verified_evidence
        validate_delivery!(evidence)
        report = coverage(evidence)
        record(evidence, coverage: report, retired: retired)
      end

      private

      attr_reader :runtime, :closing, :completion

      def verified_evidence
        validate_recovery!
        lease = closing.validated_lease
        fingerprint = verified_fingerprint(lease)
        outputs = verified_outputs(fingerprint, lease: lease)
        Evidence.new(lease: lease, fingerprint: fingerprint, outputs: outputs, candidate: completion_candidate(outputs))
      end

      def validate_recovery!
        persisted = closing.persisted_result
        return unless persisted && persisted.dig("recovery", "command") != "complete"

        error!("attempt #{closing.attempt_id} has a persisted non-completion result")
      end

      def verified_fingerprint(lease)
        fingerprint = current_fingerprint(lease)
        if writer? && closing.persisted_result && closing.persisted_result["final_fingerprint"] != fingerprint
          error!("persisted BUILD completion fingerprint does not match worktree")
        end
        fingerprint
      end

      def current_fingerprint(lease)
        return runtime.worktree.verify_writer!(lease) if writer?

        runtime.worktree.verify_reader!(closing.node, lease: lease)
      end

      def verified_outputs(fingerprint, lease:)
        outputs = closing.outputs(closing.output_expectation(fingerprint, legacy: legacy_build?))
        runtime.content_gate.validate_content_contract!(closing.node, outputs: outputs, state: closing.state, review: Review.new(pass: true, worktree: lease["worktree"]))
        outputs
      end

      def legacy_build?
        writer? && closing.persisted_result && !runtime.attempt_index.build_review_output?(closing.attempt_id, state: closing.state)
      end

      def writer?
        closing.node == runtime.run_policy.writer_node
      end

      def completion_candidate(outputs)
        return runtime.artifact_index.current_candidate(closing.state) unless writer?

        outputs.first.fetch("candidate_sha") || error!("BUILD output is missing candidate SHA")
      end

      def validate_delivery!(evidence)
        runtime.publish_completion.validate!(closing.node, evidence: evidence, publication: completion.publication)
        # A durable completion result already passed the live checks under this lease.
        if closing.node == "DONE" && !closing.persisted_result
          runtime.delivery_gate.verify_done_gates!(closing.state, candidate: evidence.candidate)
        end
      end

      def coverage(evidence)
        persisted = closing.persisted_result
        impact = persisted && persisted["outcome_impact"]
        impact ||= build_impact(evidence)
        disposition = disposition_from(persisted)
        CoverageResult.new(impact: impact, disposition: disposition)
      end

      def disposition_from(persisted)
        return persisted["outcome_disposition"] if persisted

        runtime.run_outcomes.build_outcome_disposition(closing.node, requested: completion.disposition, state: closing.state)
      end

      def build_impact(evidence)
        polarity = runtime.run_outcomes.completion_polarity(closing.node, initial: evidence.lease["fingerprint"], final: evidence.fingerprint)
        input = OutcomeCoverage::ImpactAttempt.new(node: closing.node, attempt_id: closing.attempt_id, outputs: evidence.outputs, polarity: polarity)
        runtime.run_outcomes.build_outcome_impact(input, state: closing.state)
      end

      def record(evidence, coverage:, retired:)
        links = closing.lifecycle(evidence.outputs, candidate: evidence.candidate)
        payloads = runtime.completion_events.completion_payloads(closing, completion: completion, current_candidate: evidence.candidate)
        closing.persist!(result_manifest(evidence, coverage: coverage))
        runtime.artifact_storage.emit_artifact_links(links)
        runtime.emit_many(retired + payloads)
      end

      def result_manifest(evidence, coverage:)
        recovery = runtime.completion_events.completion_recovery(completion)
        closure = Closure.new(state: "completed", final_fingerprint: evidence.fingerprint, recovery: recovery, coverage: coverage)
        runtime.lease_builder.completion_manifest(evidence.lease, closure: closure)
      end
    end
  end
end
