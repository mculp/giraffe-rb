# frozen_string_literal: true

require "forwardable"
require_relative "../../scripts/artifact_log"
require_relative "../../scripts/content_scan"
require_relative "../../scripts/coordinator_runtime"
require_relative "../../scripts/event_log"
require_relative "../../scripts/failure_log"
require_relative "shapes"
require_relative "store/logs"
require_relative "store/remote_records"
require_relative "store/transition_writer"
require_relative "store/hydration"

module PrGraph
  # Stores a run as it happens so another machine can resume it. Each append stores its
  # dependencies and transition before the local write. A failed remote write raises.
  class Store
    extend Forwardable

    class Error < StandardError; end

    UUID = Shapes::PATTERNS.fetch("uuid").delete_prefix("^").delete_suffix("$")
    ARTIFACT_ID = /\A#{UUID}\z/
    MANIFEST_NAME = /\A(?<attempt>#{UUID})\.[a-z_]+\.json\z/i
    TOOL_OUTPUT_NAME = /\A[A-Za-z0-9][A-Za-z0-9._-]{0,127}\.json\z/
    EVENT_LOG = Shapes::EVENT_LOG
    ARTIFACT_LOG = Shapes::ARTIFACT_LOG
    FAILURE_LOG = Shapes::FAILURE_LOG
    MANIFEST = Shapes::MANIFEST
    TOOL_OUTPUT = Shapes::TOOL_OUTPUT
    CALL_LOG = Shapes::CALL_LOG

    attr_reader :run_id
    def_delegators :records, :commit, :commit_evidence, :commit_manifest, :commit_tool_output, :commit_call,
                   :read_records, :supports_kind?, :latest_checkpoint

    def initialize(backend:, run_id:)
      @run_id = run_id
      @records = StoreRecords.new(backend: backend, run_id: run_id)
      @transitions = StoredTransitions.new(records)
      @logs = StoredLogs.new(self)
    end

    def open!
      records.open!
      self
    end

    def append(*transition, evidence: {}, &)
      transitions.append(StoredTransitions::Append.new(*transition), evidence: evidence, &)
    end

    def_delegators :logs, :event_log, :artifact_log, :failure_log

    def coordinator(execution_path:, session:)
      configuration = Coordinator::Configuration.new(logs: Coordinator::Logs.new(**logs.to_h))
      StoredCoordinator.new(self, execution_path: execution_path, run_id: run_id, session: session, configuration: configuration)
    end

    def hydrate(path)
      StoreHydration.new(records, logs: logs, run_id: run_id).restore(path)
    end

    private

    attr_reader :records, :transitions, :logs
  end
end
