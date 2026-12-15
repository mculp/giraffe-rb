# frozen_string_literal: true

require "json"
require "fileutils"
require "securerandom"
require "time"
require_relative "backends"
require_relative "store"
require_relative "local_store"
require_relative "config"
require_relative "current_destination"
require_relative "run_creation"
require_relative "run_answer"
require_relative "run_state"
require_relative "writer_lock"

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
      new(path, store_for(path, latest), latest).tap { |run| run.config unless inspected?(path) }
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
      mark_inspected(path)
      # The state came from the backend, so there is nothing to mirror back.
      LocalStore.new(path: path, run_id: id).append_state(state)
      [path, state]
    end

    # A restored run is marked as inspected evidence: the machine that restored it may not have the repository or
    # worktree, and Orca reports that. The marker holds no paths and no credentials.
    def self.inspected?(path) = File.file?(LocalStore.sibling(path, ".inspected.json"))

    def self.mark_inspected(path)
      target = LocalStore.sibling(path, ".inspected.json")
      tmp = "#{target}.tmp"
      File.open(tmp, "w", 0o600) { |file| file.write(JSON.generate("read_only" => true, "restored_at" => Time.now.utc.iso8601)); file.flush; file.fsync }
      File.rename(tmp, target)
    end
    private_class_method :mark_inspected

    def self.store_for(path, state)
      run_id = state.fetch("run_id")
      return LocalStore.new(path: path, run_id: run_id) unless state.dig("config", "store") == "mirrored" && !inspected?(path)
      backend = Backends.mirror(state["config"], run_id: run_id, ticket: state.dig("ticket", "id"))
      LocalStore.new(path: path, run_id: run_id, backend: backend, guard: CurrentDestination.for_run(path, run_id, backend, state["config"]))
    end
    private_class_method :store_for

    def initialize(path, store, state = nil)
      @path, @store, @state = File.expand_path(path), store, state
    end

    def reload!(records = store.read_states)
      @state = RunState.latest(records, store.run_id)
      @config = Config.new(state.fetch("config"), resolved: true) unless Run.inspected?(path)
      self
    end

    def sync = store.sync(state)

    def config = @config ||= Config.new(state.fetch("config"), resolved: true)
    def id = state.fetch("run_id")
    def directory = File.dirname(path)
    def coordinator = @coordinator ||= store.coordinator(session: state.fetch("session"), **@adapters.to_h)

    # The services DONE reconciles with, as pr_ci_adapter: and feedback_adapter:. A harness sets the ones it runs
    # with, so that what the steps read from GitHub and what the coordinator checks at DONE are the same.
    def adapters=(adapters)
      @adapters = adapters
      # A coordinator already made is kept, not rebuilt: whatever was set up on it stays, and it reads these instead.
      adapters.each { |name, adapter| @coordinator.instance_variable_set(:"@#{name}", adapter) } if @coordinator
    end
    def events = store.event_log.read(path)

    # The graph this run follows, from its event log's contract. Callers ask the run, so none of them needs to know where it is kept.
    def graph = store.event_log.contract.fetch("graph")
    def workflow = state.dig("config", "workflow_snapshot")
    def workflow_revision_id = state.dig("workflow_revision", "id") || 1

    # The read of the latest row and the append happen under the journal's exclusive lock, so a
    # workflow edit (which appends under the same lock) cannot land between them.
    def save!(proposed = state)
      check_writable!
      @state = store.append_state_after_read { |rows| next_row(proposed, rows) }
      @config = nil
      @state
    end

    def check_writable!
      return unless Run.inspected?(path)
      check_cancelled!
      raise Error, "restored run is read-only and cannot be resumed here"
    end

    # The first save of a run has no journal rows yet, so it starts from the proposed state itself.
    def next_row(proposed, rows)
      return proposed.merge("revision" => proposed.fetch("revision") + 1) if rows.empty?
      latest = RunState.latest(rows, store.run_id)
      adopt_workflow_edit(proposed, latest).merge("revision" => latest.fetch("revision") + 1)
    end
    private :next_row

    # A workflow edit is appended by the controller while this harness holds the writer lock.
    # Continue from the workflow revision in force instead of writing a stale snapshot over it.
    def adopt_workflow_edit(proposed, latest)
      snapshot = latest.dig("config", "workflow_snapshot")
      # Only a copy that still holds the pin it loaded is stale; any other pin is a tamper and must reach the chain check.
      stale = proposed.dig("config", "workflow_snapshot") == workflow
      row = snapshot && stale ? proposed.merge("config" => proposed["config"].merge("workflow_snapshot" => snapshot)) : proposed
      return row unless stale
      latest["workflow_revision"] ? row.merge("workflow_revision" => latest["workflow_revision"]) : row.except("workflow_revision")
    end
    private :adopt_workflow_edit
>>>>>>> 2bc9055 (Insert a Human Approval gate before Publish on an active run (GIR-47))

    def update(**fields) = save!(state.merge(fields.transform_keys(&:to_s)))

    def checkpoint(key, value) = update(runtime: state.fetch("runtime").merge(key => value))
    def checkpoint_entry(section, key, value) = checkpoint(section, state.fetch("runtime").fetch(section, {}).merge(key => value))

    def lock(expected_revision: nil, &block) = WriterLock.new(self).synchronize(expected_revision, &block)
    def cancel(expected_revision: nil) = WriterLock.new(self).cancel(expected_revision)
    def cancel_requested? = WriterLock.new(self).requested?

    def expect!(revision)
      return if revision.nil? || state["revision"] == revision
      raise Error, "stale revision: expected #{revision}, current #{state['revision']}"
    end

    def answer(question_id, text, expected_revision: nil)
      lock(expected_revision: expected_revision) do
        check_cancelled!
        RunAnswer.new(self).call(question_id, text)
        yield if block_given?
      end
    end

    def check_cancelled!
      raise Cancelled, "run cancelled" if state["status"] == "cancelled" || cancel_requested?
    end
  end
end
