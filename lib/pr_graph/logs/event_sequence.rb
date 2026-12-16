# frozen_string_literal: true

require_relative "schema_fields"

module PrGraph
  module Logs
    class EventAttempts
      OUTCOME_NODE = {"verify" => "VERIFY", "ci" => "CI-WATCH", "bot" => "BOT-FEEDBACK",
                      "self_review" => "SELF-REVIEW", "browser" => "REVIEW-APP", "scoring" => "VALIDATE"}.freeze

      def initialize
        @attempts = {}
      end

      def active = attempts.select { |_id, attempt| attempt["state"] == "open" }.keys

      def apply(event)
        return open(event) if event["phase"] == "start"
        attempt = find!(event["attempt_id"], context: "node #{event['phase']}")
        validate_open!(attempt, event: event)
        attempt["state"] = "closed" if event["phase"] == "done"
      end

      def verify_source!(event)
        case event["e"]
        when "edge" then verify_edge!(event)
        when "outcome" then verify_outcome!(event)
        else verify_node!(event)
        end
      end

      private

      attr_reader :attempts

      def open(event)
        id = event["attempt_id"]
        raise ContractError, "attempt #{id} already exists" if attempts.key?(id)
        attempts[id] = event.slice("node", "iteration").merge("state" => "open")
      end

      def validate_open!(attempt, event:)
        raise ContractError, "attempt #{event['attempt_id']} is already closed" unless attempt["state"] == "open"
        raise ContractError, "attempt node changed from #{attempt['node']} to #{event['node']}" unless attempt["node"] == event["node"]
        raise ContractError, "attempt iteration changed" unless attempt["iteration"] == event["iteration"]
      end

      def find!(id, context:)
        attempts.fetch(id) { raise ContractError, "#{context} references unknown attempt #{id}" }
      end

      def verify_edge!(event)
        attempt = find!(event["from_attempt_id"], context: "edge")
        return if attempt["node"] == event["from"]
        raise ContractError, "edge source #{event['from']} does not match attempt node #{attempt['node']}"
      end

      def verify_outcome!(event)
        attempt = find!(event["attempt_id"], context: "outcome")
        expected = OUTCOME_NODE.fetch(event["kind"])
        return if expected == attempt["node"]
        raise ContractError, "#{event['kind']} outcome belongs to #{expected}, not #{attempt['node']}"
      end

      def verify_node!(event)
        kind = event["e"]
        attempt = find!(event["attempt_id"], context: kind)
        return if attempt["node"] == event["node"]
        raise ContractError, "#{kind} node #{event['node']} does not match attempt node #{attempt['node']}"
      end
    end

    class EventWakes
      TRANSITIONS = {nil => ["registered"], "registered" => ["armed"], "armed" => %w[fired cancelled expired],
                     "fired" => [], "cancelled" => [], "expired" => []}.freeze

      def initialize
        @wakes = {}
      end

      def live = wakes.select { |_id, wake| %w[registered armed].include?(wake["state"]) }.keys

      def apply(event)
        prior = wakes[event["wake_id"]]
        validate_transition!(prior&.fetch("state"), to: event["state"])
        validate_identity!(prior, event: event) if prior
        wakes[event["wake_id"]] = event.slice("node", "attempt_id", "kind", "state")
      end

      private

      attr_reader :wakes

      def validate_transition!(from, to:)
        return if TRANSITIONS.fetch(from).include?(to)
        raise ContractError, "illegal wake transition #{from || 'none'} -> #{to}"
      end

      def validate_identity!(prior, event:)
        return if %w[node attempt_id kind].all? { |key| prior[key] == event[key] }
        raise ContractError, "wake source identity changed"
      end
    end

    class EventSequence
      def self.empty(version)
        {"contract_version" => version, "last_seq" => 0, "active_attempts" => [], "live_wakes" => []}
      end

      def initialize(version, schema:, attempts: EventAttempts.new, wakes: EventWakes.new)
        @version, @schema, @attempts, @wakes = version, schema, attempts, wakes
        @terminal = false
      end

      def replay(events)
        events.each_with_index { |event, index| accept(event, position: index + 1) }
        projection(events.length)
      end

      private

      attr_reader :version, :schema, :attempts, :wakes, :identity, :terminal, :published_sha

      def accept(event, position:)
        schema.call(event)
        validate_envelope!(event, position: position)
        apply(event)
      rescue ContractError => error
        raise ContractError, "sequence #{position}: #{error.message}"
      end

      def validate_envelope!(event, position:)
        raise ContractError, "event after terminal done at sequence #{position}" if terminal
        raise ContractError, "sequence #{event['seq']} must be #{position}" unless event["seq"] == position
        validate_identity!(event, position: position)
        validate_start!(event, position: position)
      end

      def validate_identity!(event, position:)
        @identity = RunIdentity.new(event["run_id"], event["session"]) unless identity
        raise ContractError, "run_id changed at sequence #{position}" unless identity.run_id == event["run_id"]
        raise ContractError, "session changed at sequence #{position}" unless identity.session == event["session"]
      end

      def validate_start!(event, position:)
        first = event["e"] == "run_start"
        raise ContractError, "first event must be run_start" if position == 1 && !first
        raise ContractError, "run_start may appear only at sequence 1" if position != 1 && first
      end

      def apply(event)
        kind = event["e"]
        return apply_attempt(event) if %w[node outcome edge task wake].include?(kind)
        @published_sha = event["candidate_sha"] if kind == "publish"
        complete(event) if kind == "done"
      end

      def apply_attempt(event)
        return attempts.apply(event) if event["e"] == "node"
        attempts.verify_source!(event)
        wakes.apply(event) if event["e"] == "wake"
      end

      def complete(event)
        validate_completion!(event)
        @terminal = true
      end

      def validate_completion!(event)
        raise ContractError, "done with open attempt(s): #{attempts.active.join(', ')}" if attempts.active.any?
        raise ContractError, "done with live wake source(s): #{wakes.live.join(', ')}" if wakes.live.any?
        raise ContractError, "done requires a prior publish event" unless published_sha
        raise ContractError, "done candidate_sha does not match latest publish" unless event["candidate_sha"] == published_sha
      end

      def projection(count)
        {"contract_version" => version, "last_seq" => count, "active_attempts" => attempts.active.sort, "live_wakes" => wakes.live.sort,
         "run_id" => identity.run_id, "session" => identity.session, "published_sha" => published_sha, "terminal" => terminal}
      end
    end
  end
end
