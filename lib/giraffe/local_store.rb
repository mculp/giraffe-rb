# frozen_string_literal: true

require_relative "errors"
require_relative "run_state"
require_relative "state_journal"
require_relative "store"
require_relative "sync_failure"
require_relative "mirror_scrub"
require_relative "backends"
require_relative "store/local_state_file"
require_relative "store/live_mirror"
require_relative "store/mirror_sync"

module Giraffe
  # Local journals are authoritative on the execution host and are also the mirror outbox.
  class LocalStore
    class MismatchedDestination < Error
      def self.new(*details)
        message, code = details
        exception(message).tap { |error| error.define_singleton_method(:code) { code } }
      end
    end

    attr_reader :path, :run_id

    def self.sibling(*location) = RunFiles.new(*location).path
    def self.read_states(path, &block) = LocalStateFile.new(path).read(&block)

    def self.mirrored(path:, run_id:, backend:, guard: LiveMirror::DEFAULT_GUARD)
      mirror = LiveMirror.new(path, run_id: run_id, backend: backend, guard: guard)
      new(path: path, run_id: run_id, mirror: mirror)
    end

    def initialize(path:, run_id:, mirror: NoMirror.new(path))
      @path, @run_id = path, run_id
      @files = LocalStateFile.new(path)
      @logs = PrGraph::StoredLogs.new(self)
      @mirror = mirror
    end

    def event_log = logs.event_log
    def artifact_log = logs.artifact_log
    def failure_log = logs.failure_log

    def coordinator(session:, **adapters)
      coordinator_logs = PrGraph::Coordinator::Logs.new(**logs.to_h)
      delivery = PrGraph::Coordinator::Delivery.new(**adapters)
      configuration = PrGraph::Coordinator::Configuration.new(logs: coordinator_logs, delivery: delivery)
      LiveCoordinator.new(self, execution_path: path, run_id: run_id, session: session, configuration: configuration)
    end

    def read_states = files.read
    def append_state(content) = append_state_after_read { content }

    def append_state_after_read(&)
      content = files.append(&)
      mirror.commit_state(content) if content
      content
    end

    def sync_status = mirror.status

    def sync(state)
      mirror.sync do
        MirrorSync.new(self, mirror: mirror).publish(state)
      end
    end

    def append(*transition, evidence: {})
      batch = PrGraph::StoredTransitions::Append.new(*transition)
      yield
      mirror.commit_events(batch, evidence: evidence)
    end

    def live_manifest(file) = mirror.commit_manifest(file)

    private

    attr_reader :logs, :files, :mirror
  end

  class LiveCoordinator
    PrGraph::StoredConstants.expose(PrGraph::Coordinator, on: self)

    def self.new(store, **options)
      PrGraph::StoredWrite.wrap(PrGraph::Coordinator.new(**options), hook: :write_manifest!) do |write, path, manifest:|
        write.call(path, manifest: manifest)
        store.live_manifest(path)
      end
    end
  end
end
