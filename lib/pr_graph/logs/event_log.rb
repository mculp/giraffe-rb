# frozen_string_literal: true

require "json"
require_relative "journal_file"
require_relative "event_graph"
require_relative "event_schema"
require_relative "event_sequence"

module PrGraph
  class EventLog
    UUID = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i.freeze
    SESSION = /\A[A-Za-z0-9_-]{1,128}\z/.freeze
    GIT_SHA = /\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z/i.freeze
    ACTIVITY_EVENTS = %w[question answer pause refusal resume].freeze
    OUTCOME_NODE = Logs::EventAttempts::OUTCOME_NODE
    WAKE_TRANSITIONS = Logs::EventWakes::TRANSITIONS
    BLOCKING_ADDED_KINDS = Logs::EventGraph::BLOCKING_KINDS

    Stream = Data.define(:path, :run_id)
    Write = Data.define(:run_id, :session, :payloads, :unique_by)
    Snapshot = Data.define(:path, :events)
    DEFAULT_CONTRACT = File.expand_path("../../../references/execution-contract-v1.json", __dir__)

    attr_reader :contract

    def initialize(contract_path: nil)
      @contract = Logs::ContractFile.new(contract_path || DEFAULT_CONTRACT, "execution", ContractError).read
      raise ContractError, "contract_version must be 1" unless contract["contract_version"] == 1
      @graph = Logs::EventGraph.new(contract.fetch("graph"))
      graph.validate!
    end

    def version = contract.fetch("contract_version")
    def read(path, allow_empty: false) = journal(path).read(allow_empty: allow_empty)

    def validate_file!(path)
      events = read(path)
      validate_sequence!(events, path: path)
      events
    end

    # Positional stream arguments remain accepted by the public log interface.
    def declared_loops(*stream) = graph.declared_loops(pinned_plan(Stream.new(*stream)))
    def added_nodes(*stream) = graph.added_nodes(pinned_plan(Stream.new(*stream)))
    def added_repair_edges(*stream) = graph.added_repair_edges(pinned_plan(Stream.new(*stream)))

    def validate_event!(event, loop_edges: nil, extra_nodes: nil)
      build_schema(extra_nodes: extra_nodes).validate(event, loop_edges: Array(loop_edges))
    end

    def validate_sequence!(events, allow_empty: false, path: nil)
      return Logs::EventSequence.empty(version) if allow_empty && events.empty?
      raise ContractError, "event log is empty; recovery: start a new v#{version} run" if events.empty?

      build_sequence(Stream.new(path, events.first["run_id"])).replay(events)
    end

    def emit(path, payload:, **identity) = emit_many(path, **identity, payloads: [payload]).first

    def emit_many(path, payloads:, unique_by: nil, **identity)
      request = Write.new(**identity, payloads: payloads, unique_by: unique_by)
      raise ContractError, "payloads must be a non-empty array" unless payloads.is_a?(Array) && payloads.any?
      schema = build_schema
      payloads.each { |payload| schema.validate_payload(payload) }
      journal(path).locked { append_request(path, request: request) }
    end

    private

    attr_reader :graph

    def append_request(path, request:)
      snapshot = Snapshot.new(path, read(path, allow_empty: true))
      validate_sequence!(snapshot.events, allow_empty: true, path: snapshot.path)
      additions = envelope(request).additions(unseen(snapshot.events, request: request), after: snapshot.events.length)
      return [] if additions.empty?
      append_checked(snapshot, additions: additions)
    end

    def append_checked(snapshot, additions:)
      validate_sequence!(snapshot.events + additions, path: snapshot.path)
      append!(snapshot.path, additions)
      additions
    end

    # StoredEventLog overrides this hook to mirror the validated append.
    def append!(*batch)
      write = Logs::JournalAppend.new(*batch)
      journal(write.path).append(write.rows)
    end

    def unseen(events, request:)
      return request.payloads unless request.unique_by
      seen = events.filter_map { |event| event[request.unique_by] }.to_set
      request.payloads.select { |payload| !payload[request.unique_by] || seen.add?(payload[request.unique_by]) }
    end

    def envelope(request)
      Logs::EventEnvelope.new(version, Logs::RunIdentity.new(request.run_id, request.session))
    end

    def journal(path)
      format = Logs::JournalFormat.new(empty: "event log is empty; recovery: start a new v#{version} run",
                                       torn: "torn final event; log was not modified", error: ContractError,
                                       legacy: "unsupported legacy event at line %s; preserve it read-only and start a new v#{version} UUID run",
                                       malformed: "malformed JSON at line %s: %s; log was not modified")
      Logs::JournalFile.new(path, format: format)
    end

    def pinned_plan(stream)
      journal = stream.path.to_s.sub(/\.jsonl\z/, ".state.jsonl")
      return nil if journal == stream.path.to_s || !File.file?(journal)
      load_plan(Stream.new(journal, stream.run_id))
    rescue StandardError => error
      raise ContractError, "cannot read the declared repair loops of this run (#{error.class}); refusing to run without their retry budgets"
    end

    def load_plan(stream)
      require_relative "../../giraffe/workflows/admission"
      Giraffe::Workflows::Admission.latest(stream.path, id: stream.run_id)&.dig("config", "workflow_snapshot")
    end

    def build_sequence(stream)
      plan = pinned_plan(stream) if stream.path
      edges = graph.declared_loops(plan).map { |loop| loop.values_at("trigger", "target") } | graph.added_repair_edges(plan)
      schema = build_schema(extra_nodes: graph.added_nodes(plan))
      Logs::EventSequence.new(version, schema: ->(event) { schema.validate(event, loop_edges: edges) })
    end

    def build_schema(extra_nodes: nil)
      Logs::EventSchema.new(contract, graph: graph, extra_nodes: extra_nodes)
    end
  end
end
