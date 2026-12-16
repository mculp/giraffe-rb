# frozen_string_literal: true

module PrGraph
  class Coordinator
    class ClosingAttempt
      include Component

      def initialize(runtime, node:, attempt_id:)
        @runtime = runtime
        @state = runtime.run_state.load_state
        @attempt = runtime.attempt_index.require_open_attempt!(state, node: node, attempt_id: attempt_id)
      end

      attr_reader :state, :attempt

      def node = attempt.fetch("node")
      def attempt_id = attempt.fetch("attempt_id")

      def retired_wakes(cancel:)
        runtime.attempt_signals.retire_live_wakes!(state, attempt_id: attempt_id, cancel: cancel)
      end

      def persisted_result
        state.dig("manifests", attempt_id, "result")
      end

      def validated_lease
        lease = runtime.lease_read.read_lease!(attempt_id)
        runtime.artifact_inputs.validate_lease_inputs!(node, lease: lease, state: state)
        lease
      end

      def output_expectation(fingerprint, legacy: false)
        OutputExpectation.new(head_sha: fingerprint && fingerprint.fetch("head"), replay_legacy_build: legacy)
      end

      def outputs(expectation)
        runtime.artifact_outputs.require_outputs!(node, attempt_id: attempt_id, state: state, expectation: expectation)
      end

      def lifecycle(outputs, candidate:)
        runtime.artifact_lineage.artifact_lifecycle_payloads(node, outputs: outputs, state: state, candidate: candidate)
      end

      def persist!(manifest)
        runtime.write_manifest!(runtime.manifest_path(attempt_id, kind: "result"), manifest: manifest)
      end

      def done_event
        attempt.slice("node", "attempt_id", "iteration").merge("e" => "node", "phase" => "done")
      end

      private

      attr_reader :runtime
    end
  end
end
