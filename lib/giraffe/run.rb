# frozen_string_literal: true

require "json"
require "fileutils"
require "securerandom"
require "time"
require_relative "backends"
require_relative "store"
require_relative "local_store"
require_relative "config"
require_relative "run_creation"
require_relative "run_state"

module Giraffe
  class Run
    attr_reader :path, :store, :state

    def self.start(config, ticket, id: SecureRandom.uuid, deferred: false)
      RunCreation.new(config.pinned, ticket, id, deferred).create do |path, state|
        store = deferred ? LocalStore.new(path: path, run_id: id) : store_for(path, state)
        new(path, store, state)
      end
    end

    def self.load(path)
      path = File.expand_path(path)
      raise Error, "run path must end in .jsonl" unless path.end_with?(".jsonl")
      latest = RunState.latest(LocalStore.read_states(path))
      new(path, store_for(path, latest), latest).tap(&:config)
    rescue KeyError => e
      raise Error, "invalid run locator: #{e.message}"
    end

    # Installs a run's last fully synced checkpoint under `destination`, read from `home` (a Backends::Home).
    # Returns its path and state.
    # `where` is the restore's flags, {context:} or {database:}, which name the backend it reads from.
    def self.restore(id, where:, ticket:, destination:)
      raise Error, "invalid run ID" unless id.match?(PrGraph::EventLog::UUID)
      home = Backends::Home.from(**where)
      destination = File.expand_path(destination)
      raise Error, "restore destination must be empty" if File.exist?(destination) && Dir.children(destination).any?
      remote = PrGraph::Store.new(backend: Backends.reader(home.settings, run_id: id, ticket: ticket), run_id: id)
      state = remote.latest_checkpoint || raise(Error, "no fully synced checkpoint")
      raise Error, "checkpoint identity mismatch" unless state["run_id"] == id && home.named_by?(state["config"])
      FileUtils.mkdir_p(destination, mode: 0o700)
      path = File.join(destination, "run.jsonl")
      remote.hydrate(path)
      # The state came from the backend, so there is nothing to mirror back.
      LocalStore.new(path: path, run_id: id).append_state(state)
      [path, state]
    end

    def self.store_for(path, state)
      run_id = state.fetch("run_id")
      backend = Backends.mirror(state["config"], run_id: run_id, ticket: state.dig("ticket", "id")) if state.dig("config", "store") == "mirrored"
      LocalStore.new(path: path, run_id: run_id, backend: backend)
    end
    private_class_method :store_for

    def initialize(path, store, state = nil)
      @path, @store, @state = File.expand_path(path), store, state
    end

    def reload!(records = store.read_states)
      @state = RunState.latest(records, store.run_id)
      @config = Config.new(state.fetch("config"), resolved: true)
      self
    end

    def sync = store.sync(state)

    def config = @config ||= Config.new(state.fetch("config"), resolved: true)
    def id = state.fetch("run_id")
    def directory = File.dirname(path)
    def coordinator = @coordinator ||= store.coordinator(session: state.fetch("session"))
    def events = store.event_log.read(path)

    # The graph this run follows, from its event log's contract. Callers ask the run, so none of them needs to know where it is kept.
    def graph = store.event_log.contract.fetch("graph")
    def workflow = state.dig("config", "workflow_snapshot")

    def save!(proposed = state)
      next_state = proposed.merge("revision" => state.fetch("revision") + 1)
      store.append_state(next_state)
      @state = next_state
    end

    def update(**fields) = save!(state.merge(fields.transform_keys(&:to_s)))

    def checkpoint(key, value) = update(runtime: state.fetch("runtime").merge(key => value))
    def checkpoint_entry(section, key, value) = checkpoint(section, state.fetch("runtime").fetch(section, {}).merge(key => value))

    def lock(expected_revision: nil)
      File.open(File.join(directory, "harness.lock"), File::RDWR | File::CREAT | File::NOFOLLOW, 0o600) do |lock|
        raise RunLocked, "this run already has an active harness" unless lock.flock(File::LOCK_EX | File::LOCK_NB)
        reload!.expect!(expected_revision)
        yield
      end
    end

    def expect!(revision)
      return if revision.nil? || state["revision"] == revision
      raise Error, "stale revision: expected #{revision}, current #{state['revision']}"
    end

    def answer(question_id, text, expected_revision: nil)
      lock(expected_revision: expected_revision) do
        check_cancelled!
        update(**RunState.answer(state, question_id, text))
        yield if block_given?
      end
    end

    def cancel_requested? = File.exist?(cancel_path)

    def check_cancelled!
      raise Cancelled, "run cancelled" if state["status"] == "cancelled" || cancel_requested?
    end

    # An active harness sees the request and stops itself; an idle run is marked here.
    def cancel(expected_revision: nil)
      request_cancel(expected_revision)
      lock { update(status: "cancelled", error: "Cancellation requested by the operator") }
    rescue RunLocked
      nil
    end

    private

    # A running writer owns harness.lock. Hold the journal's shared lock across the
    # revision check and the cancellation request so an append cannot slip between.
    def request_cancel(revision)
      LocalStore.read_states(path) do |rows|
        reload!(rows).expect!(revision)
        check_cancellable!
        File.write(cancel_path, "cancel\n", mode: "wx", perm: 0o600) unless cancel_requested?
      end
    end

    def check_cancellable!
      raise Error, "a published run cannot be cancelled" if state["status"] == "draft_pr"
      raise Error, "a finished workflow cannot be cancelled" if %w[planned verified].include?(state["status"])
    end

    def cancel_path = File.join(directory, "cancel.request")
  end
end
