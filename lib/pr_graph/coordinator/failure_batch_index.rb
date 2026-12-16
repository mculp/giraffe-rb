# frozen_string_literal: true

module PrGraph
  class Coordinator
    class FailureBatchIndex
      include Component

      def initialize(runtime, findings:)
        @runtime = runtime
        @findings = findings
        @by_occurrence = findings.to_h { |finding| [finding.fetch("occurrence_id"), finding] }
        @claimed = {}
        @batches = {}
      end

      def add(attempt, batch:)
        return unless batch

        runtime.failure_batch_validation.validate!(batch, findings: by_occurrence)
        id = batch["batch_id"]
        error!("duplicate failure batch id #{id}") if batches[id]
        register(batch, attempt: attempt)
      end

      def pending
        findings.reject { |finding| claimed.key?(finding.fetch("occurrence_id")) }
      end

      def processing = in_state("processing")
      def processed = in_state("processed")

      private

      attr_reader :runtime, :findings, :by_occurrence, :claimed, :batches

      def register(batch, attempt:)
        id = batch["batch_id"]
        batch.fetch("failures").each { |failure| record_occurrences(failure, batch_id: id) }
        batches[id] = batch.merge("build_attempt_id" => attempt.fetch("attempt_id"), "state" => state_for(attempt), "done_seq" => attempt["done_seq"])
      end

      def record_occurrences(failure, batch_id:)
        failure.fetch("occurrence_ids").each do |id|
          error!("failure occurrence #{id} was claimed twice") if claimed[id]
          claimed[id] = batch_id
        end
      end

      def state_for(attempt)
        attempt.fetch("state") == "open" ? "processing" : "processed"
      end

      def in_state(state)
        batches.values.select { |batch| batch["state"] == state }
      end
    end
  end
end
