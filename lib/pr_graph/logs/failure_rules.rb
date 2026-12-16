# frozen_string_literal: true

require_relative "event_log"

module PrGraph
  module Logs
    FailureIdentity = Data.define(:failure_id, :revision)

    module FailureValidation
      private

      def error!(message) = raise(FailureLog::FailureError, message)
      def uuid?(value) = value.is_a?(String) && value.match?(EventLog::UUID)
      def text?(value) = value.is_a?(String) && !value.strip.empty?

      def uuid_list?(values)
        values.is_a?(Array) && values.uniq == values && values.all? { |id| uuid?(id) }
      end
    end

    class FailureRules
      include FailureValidation

      def initialize(contract, execution_log:)
        @contract, @execution_log = contract, execution_log
      end

      def version = contract.fetch("failure_contract_version")
      def cap = contract.fetch("max_consecutive_cycles")

      def validate_contract!
        error!("failure_contract_version must be 1") unless contract["failure_contract_version"] == 1
        error!("failure execution version mismatch") unless contract["execution_contract_version"] == execution_log.version
        error!("max_consecutive_cycles must be positive") unless contract["max_consecutive_cycles"].is_a?(Integer) && cap.positive?
        error!("failure contract must define finding, resume, and stop") unless contract.dig("events")&.keys&.sort == %w[finding resume stop]
      end

      def validate_event!(event)
        error!("failure event must be a JSON object") unless event.is_a?(Hash)
        spec = contract.dig("events", event["e"])
        error!("unknown failure event type #{event['e'].inspect}") unless spec
        validate_fields!(event, required: contract.dig("envelope", "required") + spec.fetch("required"))
        validate_envelope!(event)
      end

      def validate_finding!(finding)
        error!("failure finding must be a JSON object") unless finding.is_a?(Hash)
        required = contract.dig("events", "finding", "required") - ["occurrence_id"]
        validate_fields!(finding, required: required, optional: ["occurrence_id"], label: "finding")
        validate_identity!(FailureIdentity.new(*finding.values_at("failure_id", "revision")))
      end

      def validate_resume!(resume)
        error!("failure resume must be a JSON object") unless resume.is_a?(Hash)
        required = %w[run_id session question_id lifted_stop_ids cleared_batch_ids reason]
        validate_fields!(resume, required: required, optional: ["resume_id"], label: "resume")
      end

      def validate_identity!(identity)
        error!("missing or malformed failure identity") unless identity.failure_id.is_a?(String) && identity.failure_id.match?(FailureLog::ID)
        error!("missing or malformed failure revision") unless identity.revision.is_a?(String) && identity.revision.match?(FailureLog::REVISION)
        true
      end

      private

      attr_reader :contract, :execution_log

      def validate_fields!(event, required:, optional: [], label: nil)
        missing, unknown = required - event.keys, event.keys - required - optional
        error!("missing required#{" #{label}" if label} field(s): #{missing.join(', ')}") if missing.any?
        description = label ? "#{label} field(s)" : "field(s) for #{event['e']}"
        error!("unknown #{description}: #{unknown.join(', ')}") if unknown.any?
      end

      def validate_envelope!(event)
        error!("v must equal #{version}") unless event["v"] == version
        error!("run_id has invalid UUID format") unless uuid?(event["run_id"])
        error!("session has invalid format") unless event["session"].is_a?(String) && event["session"].match?(EventLog::SESSION)
        error!("seq must be positive") unless event["seq"].is_a?(Integer) && event["seq"].positive?
        validate_timestamp!(event["ts"])
      end

      def validate_timestamp!(timestamp)
        error!("ts has invalid UTC timestamp format") unless timestamp.is_a?(String)
        Time.iso8601(timestamp)
        error!("ts must be UTC") unless timestamp.end_with?("Z")
      rescue ArgumentError
        error!("ts has invalid UTC timestamp format")
      end
    end

    class FailureBatches
      include FailureValidation

      def initialize(rules) = @rules = rules

      def build(pending:, candidate_sha:, batch_id:)
        error!("BUILD cannot claim an empty failure queue") unless pending.is_a?(Array) && pending.any?
        error!("failure batch id is invalid") unless uuid?(batch_id)
        validate_candidate!(candidate_sha, pending: pending)
        {"batch_id" => batch_id, "candidate_sha" => candidate_sha, "failures" => grouped(pending)}
      end

      def consecutive(processed_batches:, failure_id:, cleared_batch_ids:)
        rules.validate_identity!(FailureIdentity.new(failure_id, "history"))
        cleared = cleared_batch_ids.to_set
        ordered = processed_batches.sort_by { |batch| batch.fetch("done_seq") }
        ordered.reverse.take_while { |batch| consecutive?(batch, cleared: cleared, failure_id: failure_id) }.reverse
      end

      private

      attr_reader :rules

      def consecutive?(batch, cleared:, failure_id:)
        return false if cleared.include?(batch.fetch("batch_id"))
        batch.fetch("failures").map { |failure| failure.fetch("failure_id") }.include?(failure_id)
      end

      def validate_candidate!(sha, pending:)
        error!("failure batch candidate is invalid") unless sha.is_a?(String) && sha.match?(EventLog::GIT_SHA)
        error!("failure queue contains a non-current candidate") unless pending.all? { |finding| finding["candidate_sha"] == sha }
      end

      def grouped(pending)
        pending.group_by { |finding| finding.fetch("failure_id") }.sort.map { |id, findings| group(id, findings: findings) }
      end

      def group(id, findings:)
        rules.validate_identity!(FailureIdentity.new(id, findings.first.fetch("revision")))
        occurrences = findings.map { |finding| finding.fetch("occurrence_id") }.sort
        error!("failure batch occurrence identities are invalid") unless uuid_list?(occurrences)
        {"failure_id" => id, "occurrence_ids" => occurrences}
      end
    end
  end
end
