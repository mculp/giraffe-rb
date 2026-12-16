# frozen_string_literal: true

module PrGraph
  # Decorates the existing writer on one journal or coordinator instance. Its own
  # validation, lock, error handling and public interface continue to run on that instance.
  module StoredWrite
    def self.wrap(target, hook:, &write)
      original = target.method(hook)
      target.define_singleton_method(hook) { |*args, **keywords| write.call(original, *args, **keywords) }
      target.singleton_class.class_eval { private hook }
      target
    end
  end

  # Mirrors constants from a wrapped log or coordinator onto its stored proxy class.
  module StoredConstants
    def self.expose(source, on:)
      source.constants(false).each { |name| on.const_set(name, source.const_get(name, false)) }
    end
  end

  class StoredLogs
    def initialize(store) = @store = store

    def event_log = @event_log ||= StoredEventLog.new(store)
    def artifact_log = @artifact_log ||= StoredArtifactLog.new(store, execution_log: event_log)
    def failure_log = @failure_log ||= StoredFailureLog.new(store, execution_log: event_log)

    def to_h = {event_log: event_log, artifact_log: artifact_log, failure_log: failure_log}

    private

    attr_reader :store
  end

  class StoredEventLog
    extend Forwardable
    StoredConstants.expose(EventLog, on: self)
    def_delegators :log, :contract, :version, :read, :validate_file!, :declared_loops, :added_nodes, :added_repair_edges,
                   :validate_event!, :validate_sequence!, :emit, :emit_many

    def initialize(store, contract_path: nil)
      @log = StoredWrite.wrap(EventLog.new(contract_path: contract_path), hook: :append!) do |append, path, rows|
        store.append(Store::EVENT_LOG, path, rows) { append.call(path, rows) }
      end
    end

    private

    attr_reader :log
  end

  class StoredArtifactLog
    extend Forwardable
    StoredConstants.expose(ArtifactLog, on: self)
    def_delegators :log, :contract, :version, :read, :validate_event!, :validate_file!, :validate_sequence!,
                   :inspect_sequence!, :store, :check, :emit, :emit_many

    def initialize(store, contract_path: nil, execution_log: EventLog.new)
      @log = StoredWrite.wrap(ArtifactLog.new(contract_path: contract_path, execution_log: execution_log), hook: :append!) do |append, path, rows|
        store.append(Store::ARTIFACT_LOG, path, rows, evidence: evidence(rows, path: path)) { append.call(path, rows) }
      end
    end

    private

    attr_reader :log

    def evidence(rows, path:)
      rows.select { |row| row["e"] == "artifact" }.to_h do |row|
        [row, File.binread(File.join(File.dirname(path), row.fetch("content_ref")))]
      end
    end
  end

  class StoredFailureLog
    extend Forwardable
    StoredConstants.expose(FailureLog, on: self)
    def_delegators :log, :contract, :version, :max_consecutive_cycles, :read, :validate_file!, :validate_sequence!,
                   :record_resume, :record, :validate_identity!, :build_batch, :consecutive_batches, :stop_history

    def initialize(store, contract_path: nil, execution_log: EventLog.new)
      @log = StoredWrite.wrap(FailureLog.new(contract_path: contract_path, execution_log: execution_log), hook: :append_events!) do |append, path, rows|
        store.append(Store::FAILURE_LOG, path, rows) { append.call(path, rows) }
      end
    end

    private

    attr_reader :log
  end

  class StoredCoordinator
    StoredConstants.expose(Coordinator, on: self)

    def self.new(store, **options)
      StoredWrite.wrap(Coordinator.new(**options), hook: :write_manifest!) do |write, path, manifest:|
        store.commit_manifest(File.basename(path), "#{JSON.pretty_generate(manifest)}\n") unless File.exist?(path)
        write.call(path, manifest: manifest)
      end
    end
  end
end
