# frozen_string_literal: true

require_relative "artifact_rules"

module PrGraph
  module Logs
    class ArtifactExecution
      attr_reader :identity

      def initialize(events)
        raise ContractError, "execution log is empty" if events.empty?
        @identity = RunIdentity.new(**events.first.slice("run_id", "session").transform_keys(&:to_sym))
        @attempts, @closed, @wakes = {}, Set.new, {}
        events.each { |event| index(event) }
      end

      def node_for(id) = attempts[id]
      def wake_for(id) = wakes[id]

      def validate_live!(payloads)
        payloads.each do |payload|
          next unless payload["e"] == "artifact" && closed.include?(payload["attempt_id"])
          raise ContractError, "artifact attempt #{payload['attempt_id']} is already closed"
        end
      end

      private

      attr_reader :attempts, :closed, :wakes

      def index(event)
        case event["e"]
        when "node" then index_attempt(event)
        when "wake" then wakes[event["wake_id"]] = event
        end
      end

      def index_attempt(event)
        id = event["attempt_id"]
      return closed.add(id) if event["phase"] == "done"
      return unless event["phase"] == "start"
      attempts[id] = event["node"]
      closed.delete(id)
      end
    end

    class ArtifactEntries
      attr_reader :artifacts, :statuses, :links

      def initialize
        @artifacts, @statuses, @links, @link_ids = {}, {}, [], Set.new
      end

      def add(event)
        id = event["artifact_id"]
        ensure_unused!(id)
        artifacts[id] = event
        statuses[id] = "current"
      end

      def ensure_unused!(id)
        raise ContractError, "artifact_id #{id} already exists" if artifacts.key?(id)
      end

      def link(event)
        raise ContractError, "link_id #{event['link_id']} already exists" unless link_ids.add?(event["link_id"])
        from, to = event.values_at("from_artifact_id", "to_artifact_id")
        validate_link!(from, to: to)
        statuses[to] = link_status(event)
        links << event
      end

      private

      attr_reader :link_ids

      def validate_link!(from, to:)
        raise ContractError, "artifact link cannot target itself" if from == to
        raise ContractError, "link source #{from} does not exist" unless artifacts[from]
        raise ContractError, "link target #{to} does not exist" unless artifacts[to]
        raise ContractError, "link source #{from} is not current" unless statuses[from] == "current"
        raise ContractError, "link target #{to} is already #{statuses[to]}" unless statuses[to] == "current"
      end

      def link_status(event)
        return "invalidated" unless event["relation"] == "supersedes"
        validate_supersession!(event)
        "superseded"
      end

      def validate_supersession!(event)
        source, target = event.values_at("from_artifact_id", "to_artifact_id").map { |id| artifacts.fetch(id) }
        unless source.values_at("family", "node") == target.values_at("family", "node")
          raise ContractError, "supersession requires matching artifact family and node"
        end
      end
    end

    class ArtifactSequence
      def initialize(rules, execution:, integrity:, entries: ArtifactEntries.new)
        @rules, @execution, @integrity, @entries = rules, execution, integrity, entries
        @schema = rules.schema
      end

      def replay(events, version:, required_outcomes: [])
        events.each_with_index { |event, index| accept(event, position: index + 1) }
        ArtifactProjection.new(entries, rules: rules).snapshot(version, size: events.length, required_outcomes: required_outcomes)
      end

      private

      attr_reader :rules, :execution, :integrity, :entries, :schema

      def accept(event, position:)
        schema.validate(event)
        validate_identity!(event, position: position)
        apply(event)
      rescue ContractError => error
        raise ContractError, "artifact sequence #{position}: #{error.message}"
      end

      def apply(event)
        add(event) if event["e"] == "artifact"
        entries.link(event) if event["e"] == "link"
      end

      def validate_identity!(event, position:)
        raise ContractError, "sequence #{event['seq']} must be #{position}" unless event["seq"] == position
        raise ContractError, "run_id changed at sequence #{position}" unless event["run_id"] == execution.identity.run_id
        raise ContractError, "session changed at sequence #{position}" unless event["session"] == execution.identity.session
      end

      def add(event)
        entries.ensure_unused!(event["artifact_id"])
        rules.validate_artifact!(event, execution: execution)
        integrity.validate(event)
        entries.add(event)
      end
    end

    class ArtifactProjection
      def initialize(entries, rules:)
        @entries, @rules = entries, rules
      end

      def snapshot(version, size:, required_outcomes:)
        {"artifact_contract_version" => version, "last_seq" => size, "artifacts" => artifacts, "links" => links,
         "coverage" => coverage(rules.required_outcomes(required_outcomes))}
      end

      private

      attr_reader :entries, :rules

      def artifacts
        entries.artifacts.values.map do |event|
          event.slice("artifact_id", "family", "node", "attempt_id", "candidate_sha")
               .merge("status" => entries.statuses.fetch(event["artifact_id"]), "covered_outcomes" => event["covered_outcomes"])
        end
      end

      def links = entries.links.map { |link| link.slice("link_id", "relation", "from_artifact_id", "to_artifact_id", "reason") }

      def coverage(required)
        evidence = evidence_by_outcome
        covered = required.select { |outcome| evidence.key?(outcome) }
        {"required" => required, "covered" => covered, "uncovered" => required - covered, "evidence" => evidence.sort.to_h}
      end

      def evidence_by_outcome
        entries.artifacts.each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |(id, artifact), evidence|
          next unless entries.statuses[id] == "current" && rules.quality?(artifact["family"])
          artifact["covered_outcomes"].each { |outcome| evidence[outcome] << id }
        end
      end
    end
  end
end
