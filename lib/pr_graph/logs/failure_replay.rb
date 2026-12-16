# frozen_string_literal: true

require_relative "failure_rules"

module PrGraph
  module Logs
    FindingKey = Data.define(:failure_id, :source_node, :candidate_sha, :revision) do
      def self.for(finding) = new(*finding.values_at("failure_id", "source_node", "candidate_sha", "revision"))
    end

    class FailureExecution
      include FailureValidation

      attr_reader :identity

      def initialize(events, nodes:)
        error!("execution log is empty") if events.empty?
        @identity = RunIdentity.new(events.first.fetch("run_id"), events.first.fetch("session"))
        @attempts = attempts_in(events)
        @nodes = nodes | @attempts.values
      end

      def verify_source!(event)
        error!("unknown failure source node") unless nodes.include?(event["source_node"])
        source = attempts[event["source_attempt_id"]]
        error!("failure references unknown source attempt") unless source
        error!("failure source node does not match its attempt") unless source == event["source_node"]
      end

      private

      attr_reader :attempts, :nodes

      def attempts_in(events)
        events.filter_map do |event|
          event.values_at("attempt_id", "node") if event["e"] == "node" && event["phase"] == "start"
        end.to_h
      end
    end

    class Findings
      include FailureValidation

      attr_reader :records

      def initialize(rules, execution:)
        @rules, @execution = rules, execution
        @records, @occurrences, @keys = [], {}, Set.new
      end

      def record(event)
        validate!(event)
        error!("duplicate failure source revision") unless keys.add?(FindingKey.for(event))
        occurrences[event["occurrence_id"]] = event
        records << event
      end

      def occurrence(id) = occurrences[id]

      private

      attr_reader :rules, :execution, :occurrences, :keys

      def validate!(event)
        rules.validate_identity!(FailureIdentity.new(*event.values_at("failure_id", "revision")))
        validate_occurrence!(event["occurrence_id"])
        execution.verify_source!(event)
        validate_details!(event)
      end

      def validate_occurrence!(id)
        error!("occurrence_id has invalid UUID format") unless uuid?(id)
        error!("duplicate occurrence_id #{id}") if occurrences.key?(id)
      end

      def validate_details!(event)
        sha, reason, ids = event.values_at("candidate_sha", "reason", "artifact_ids")
        error!("failure candidate has invalid Git SHA") unless sha.is_a?(String) && sha.match?(EventLog::GIT_SHA)
        error!("failure reason must not be empty") unless text?(reason)
        error!("failure artifact_ids must contain unique artifact UUIDs") unless uuid_list?(ids) && !ids.empty?
      end
    end

    class FailureStops
      include FailureValidation

      attr_reader :records

      def initialize(findings, cap:)
        @findings, @cap = findings, cap
        @records, @ids, @lifted = [], Set.new, Set.new
      end

      def record(event)
        validate_stop_id!(event["stop_id"])
        validate_trigger!(event)
        validate_cycles!(event)
        records << event
      end

      def lift(ids)
        error!("resume lifted_stop_ids must contain unique UUIDs") unless uuid_list?(ids)
        ids.each { |id| validate_lift!(id) }
        lifted.merge(ids)
      end

      def active = records.reject { |stop| lifted.include?(stop["stop_id"]) }

      private

      attr_reader :findings, :cap, :ids, :lifted

      def validate_stop_id!(id)
        error!("stop_id has invalid UUID format") unless uuid?(id)
        error!("duplicate stop_id #{id}") unless ids.add?(id)
      end

      def validate_trigger!(event)
        finding = findings.occurrence(event["triggering_occurrence_id"])
        error!("stop references unknown triggering occurrence") unless finding
        error!("stop failure identity does not match occurrence") unless event["failure_id"] == finding["failure_id"]
      end

      def validate_cycles!(event)
        cycles, batches = event.values_at("processed_cycles", "batch_ids")
        error!("stop processed_cycles is below the recurrence cap") unless cycles.is_a?(Integer) && cycles >= cap
        error!("stop batch_ids do not prove processed cycles") unless uuid_list?(batches) && batches.length == cycles
        error!("stop reason must not be empty") unless text?(event["reason"])
      end

      def validate_lift!(id)
        error!("resume references unknown stop #{id}") unless ids.include?(id)
        error!("stop #{id} was already lifted") if lifted.include?(id)
      end
    end

    class FailureResumes
      include FailureValidation

      attr_reader :records

      def initialize(stops)
        @stops = stops
        @records, @ids, @cleared = [], Set.new, Set.new
      end

      def record(event)
        validate!(event)
        stops.lift(event["lifted_stop_ids"])
        clear!(event["cleared_batch_ids"])
        records << event
      end

      def cleared_ids = cleared.to_a.sort

      private

      attr_reader :ids, :cleared, :stops

      def clear!(batch_ids)
        error!("resume cleared_batch_ids must contain unique UUIDs") unless uuid_list?(batch_ids)
        cleared.merge(batch_ids)
      end

      def validate!(event)
        id = event["resume_id"]
        error!("resume_id has invalid UUID format") unless uuid?(id)
        error!("duplicate resume_id #{id}") unless ids.add?(id)
        error!("resume question_id must not be empty") unless text?(event["question_id"])
        error!("resume reason must not be empty") unless text?(event["reason"])
      end
    end

    class FailureReplay
      include FailureValidation

      def initialize(rules, execution:)
        @rules, @execution = rules, execution
        @findings = Findings.new(rules, execution: execution)
        @stops = FailureStops.new(@findings, cap: rules.cap)
        @resumes = FailureResumes.new(@stops)
      end

      def replay(events)
        events.each_with_index { |event, index| record(event, position: index + 1) }
        snapshot(events.length)
      end

      private

      attr_reader :rules, :execution, :findings, :stops, :resumes

      def record(event, position:)
        rules.validate_event!(event)
        validate_identity!(event, position: position)
        recorder(event["e"]).record(event)
      rescue ContractError => error
        raise FailureLog::FailureError, "failure sequence #{position}: #{error.message}"
      end

      def validate_identity!(event, position:)
        error!("sequence #{event['seq']} must be #{position}") unless event["seq"] == position
        error!("run_id changed at sequence #{position}") unless event["run_id"] == execution.identity.run_id
        error!("session changed at sequence #{position}") unless event["session"] == execution.identity.session
      end

      def recorder(kind) = {"finding" => findings, "stop" => stops, "resume" => resumes}.fetch(kind)

      def snapshot(size)
        active = stops.active
        {"failure_contract_version" => rules.version, "last_seq" => size, "findings" => findings.records, "stops" => stops.records,
         "active_stops" => active, "resumes" => resumes.records, "cleared_batch_ids" => resumes.cleared_ids, "stopped" => active.any?}
      end
    end
  end
end
