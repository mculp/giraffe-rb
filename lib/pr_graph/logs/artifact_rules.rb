# frozen_string_literal: true

require_relative "event_log"

module PrGraph
  module Logs
    class ArtifactRules
      SHA256 = /\A[0-9a-f]{64}\z/i.freeze
      OUTCOME_ID = /\A[A-Za-z0-9][A-Za-z0-9._:\/-]{0,127}\z/.freeze
      REF = %r{\A[A-Za-z0-9_.-]+\.artifacts/[0-9a-f-]{36}\.blob\z}i

      def initialize(contract, execution_log:)
        @contract, @execution_log = contract, execution_log
      end

      def validate_contract!
        raise ContractError, "artifact_contract_version must be 1" unless contract["artifact_contract_version"] == 1
        validate_execution_version!
        raise ContractError, "artifact families must not be empty" if families.empty?
        families.each { |name, rules| validate_family!(name, rules: rules) }
      end

      def schema = RecordSchema.new(contract, fields: fields, label: "artifact ")
      def quality?(family) = families.fetch(family).fetch("quality")

      def validate_artifact!(event, execution:)
        verify_attempt!(event, execution: execution)
        family = families.fetch(event["family"])
        verify_family!(event, rules: family)
        verify_quality!(event) if family.fetch("quality")
        verify_coverage_and_wake!(event, execution: execution, family: family)
      end

      def required_outcomes(values)
        raise ContractError, "required outcomes must be an array" unless values.is_a?(Array)
        raise ContractError, "required outcomes must contain only strings" unless values.all? { |outcome| outcome.is_a?(String) }
        validator = fields
        values.uniq.sort.each { |outcome| validator.validate_format("required_outcome", value: outcome, format: "outcome_id") }
      end

      private

      attr_reader :contract, :execution_log

      def families = contract.fetch("families")
      def execution_nodes = execution_log.contract.fetch("graph").fetch("nodes")
      def added_node_id?(value) = value.is_a?(String) && value.match?(/\Aw-[a-z0-9-]{1,48}\z/)

      def fields
        SchemaFields.new(types: %w[string integer boolean array null], formats: formats, label: "artifact ",
                         format_value: ->(value) { !value.nil? })
      end

      def formats
        {"uuid" => EventLog::UUID.method(:match?), "session" => EventLog::SESSION.method(:match?), "git_sha" => EventLog::GIT_SHA.method(:match?),
         "sha256" => SHA256.method(:match?), "node" => ->(value) { execution_nodes.include?(value) || added_node_id?(value) },
         "artifact_family" => families.method(:key?), "artifact_ref" => REF.method(:match?), "outcome_id" => OUTCOME_ID.method(:match?),
         "utc_timestamp" => ->(value) { value.end_with?("Z") && Time.iso8601(value) }}
      end

      def validate_execution_version!
        return if contract["execution_contract_version"] == execution_log.version
        raise ContractError, "artifact contract requires execution contract v#{contract['execution_contract_version']}"
      end

      def validate_family!(name, rules:)
        raise ContractError, "artifact family #{name} must name at least one node" unless rules["nodes"].is_a?(Array) && rules["nodes"].any?
        unknown = rules["nodes"] - execution_nodes
        raise ContractError, "artifact family #{name} has unknown nodes: #{unknown.join(', ')}" if unknown.any?
        raise ContractError, "artifact family #{name} must declare quality" unless [true, false].include?(rules["quality"])
        raise ContractError, "artifact family #{name} must declare wake_required" unless [true, false].include?(rules["wake_required"])
      end

      def verify_attempt!(event, execution:)
        attempt = execution.node_for(event["attempt_id"])
        raise ContractError, "artifact references unknown attempt #{event['attempt_id']}" unless attempt
        raise ContractError, "artifact node #{event['node']} does not match attempt node #{attempt}" unless event["node"] == attempt
      end

      def verify_family!(event, rules:)
        return if rules.fetch("nodes").include?(event["node"])
        return if event["family"] == "verification" && added_node_id?(event["node"])
        raise ContractError, "artifact family #{event['family']} does not belong to #{event['node']}"
      end

      def verify_quality!(event)
        id = event["artifact_id"]
        raise ContractError, "quality artifact #{id} requires candidate_sha" unless event["candidate_sha"]
        raise ContractError, "quality artifact #{id} requires at least one covered outcome" if event["covered_outcomes"].empty?
        raise ContractError, "quality artifact #{id} candidate_sha must match input_sha" unless event["candidate_sha"] == event["input_sha"]
      end

      def verify_coverage_and_wake!(event, execution:, family:)
        id = event["artifact_id"]
        raise ContractError, "artifact #{id} contains duplicate covered outcomes" unless event["covered_outcomes"].uniq == event["covered_outcomes"]
        raise ContractError, "artifact family #{event['family']} requires a wake source" if family.fetch("wake_required") && !event["wake_id"]
        verify_wake!(event, wake: execution.wake_for(event["wake_id"])) if event["wake_id"]
      end

      def verify_wake!(event, wake:)
        raise ContractError, "artifact references unknown wake source #{event['wake_id']}" unless wake
        unless wake.values_at("attempt_id", "node") == event.values_at("attempt_id", "node")
          raise ContractError, "artifact wake source does not belong to its attempt"
        end
        raise ContractError, "artifact wake source has not fired" unless wake["state"] == "fired"
      end
    end
  end
end
