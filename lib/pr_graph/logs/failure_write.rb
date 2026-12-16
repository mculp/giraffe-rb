# frozen_string_literal: true

require "securerandom"
require_relative "failure_replay"

module PrGraph
  module Logs
    class FailureWrite
      include FailureValidation

      def initialize(events, envelope:, projection:, cap:)
        @events, @envelope, @projection, @cap = events, envelope, projection, cap
      end

      def finding(input, stop_history:)
        duplicate = existing(input)
        return repeat(duplicate, input: input, stop_history: stop_history) if duplicate

        payload = input.merge("e" => "finding", "occurrence_id" => SecureRandom.uuid)
        additions = stamp([payload, stop_payload(payload, history: stop_history)].compact)
        [additions, result(additions.first, duplicate: false, stop: additions[1])]
      end

      def resume(input)
        payload = input.slice("question_id", "lifted_stop_ids", "cleared_batch_ids", "reason")
        stamp([payload.merge("e" => "resume", "resume_id" => resume_id(input))])
      end

      private

      attr_reader :events, :envelope, :projection, :cap

      def existing(input)
        key = FindingKey.for(input)
        projection.fetch("findings").find { |record| FindingKey.for(record) == key }
      end

      def repeat(duplicate, input:, stop_history:)
        verify_duplicate!(duplicate, input: input)
        prior_stop = projection.fetch("stops").find { |stop| stop["triggering_occurrence_id"] == duplicate["occurrence_id"] }
        additions = prior_stop ? [] : stamp([stop_payload(duplicate, history: stop_history)].compact)
        [additions, result(duplicate, duplicate: true, stop: prior_stop || additions.first)]
      end

      def verify_duplicate!(duplicate, input:)
        actual = duplicate.except("v", "run_id", "seq", "ts", "session", "e", "occurrence_id")
        error!("duplicate failure revision conflicts with persisted finding") unless actual == input.except("occurrence_id")
      end

      def stop_payload(finding, history:)
        return unless history
        batches = history.fetch("batch_ids")
        {"e" => "stop", "stop_id" => SecureRandom.uuid, "failure_id" => finding.fetch("failure_id"),
         "triggering_occurrence_id" => finding.fetch("occurrence_id"), "processed_cycles" => batches.length,
         "batch_ids" => batches, "reason" => "failure recurred after #{cap} consecutive BUILD cycles"}
      end

      def stamp(payloads) = envelope.additions(payloads, after: events.length)

      def resume_id(input)
        id = input["resume_id"]
        id ? id : SecureRandom.uuid
      end

      def result(finding, duplicate:, stop:) = {"finding" => finding, "deduplicated" => duplicate, "stop" => stop}
    end
  end
end
