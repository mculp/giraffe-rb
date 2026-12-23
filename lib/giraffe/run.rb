# frozen_string_literal: true

require "json"
require "monitor"
require "fileutils"
require "securerandom"
require "time"
require_relative "backends"
require_relative "store"
require_relative "local_store"
require_relative "config"
require_relative "current_destination"
require_relative "run_creation"
require_relative "run_restore"
require_relative "run_answer"
require_relative "run_activity"
require_relative "run_state"
require_relative "writer_lock"

module Giraffe
  class Run
    attr_reader :path, :store, :state

    def self.start(config, ticket:, **options)
      id, deferred = options.fetch(:id, SecureRandom.uuid), options.fetch(:deferred, false)
      creation = RunCreation.new(config: config.pinned, ticket: ticket, id: id, options: options.slice(:deferred, :kind, :parent_run_id, :children))
      creation.create do |path, state|
        new(path, store: deferred ? LocalStore.new(path: path, run_id: id) : store_for(path, state: state), state: state)
      end
    end

    def self.load(path)
      expanded = File.expand_path(path)
      raise Error, "run path must end in .jsonl" unless expanded.end_with?(".jsonl")
      open_loaded(expanded)
    rescue KeyError => error
      raise Error, "invalid run locator: #{error.message}"
    end

    def self.open_loaded(path)
      latest = RunState.latest(LocalStore.read_states(path))
      new(path, store: store_for(path, state: latest), state: latest).tap { |run| run.config unless inspected?(path) }
    end
    private_class_method :open_loaded

    def self.restore(id, where:, destination:, ticket: nil)
      RunRestore.call(id, where: where, destination: destination, ticket: ticket)
    end

    def self.inspected?(path) = RunRestore.inspected?(path)

    def self.store_for(path, state:)
      run_id = state.fetch("run_id")
      return LocalStore.new(path: path, run_id: run_id) unless state.dig("config", "store") == "mirrored" && !inspected?(path)
      backend = Backends.mirror(state["config"], run_id: run_id, ticket: state.dig("ticket", "id"))
      LocalStore.mirrored(path: path, run_id: run_id, backend: backend, guard: CurrentDestination.for_run(path, run_id, backend, state["config"]))
    end
    private_class_method :store_for

    def initialize(path, store:, state: nil)
      @path, @store, @state = File.expand_path(path), store, state
      @writes = Monitor.new
      @adapters = {}
      @delivery_targets = []
    end

    def reload!(records = store.read_states)
      @state = RunState.latest(records, id: store.run_id)
      @config = Config.new(state.fetch("config"), resolved: true) unless Run.inspected?(path)
      self
    end

    def sync = activity.sync
    def activate! = activity.activate!
    def activate_queued! = activity.activate_queued!
    def config = @config ||= Config.new(state.fetch("config"), resolved: true)
    def id = state.fetch("run_id")
    def directory = File.dirname(path)
    def coordinator = @coordinator ||= build_coordinator

    def adapters=(value)
      @adapters = value
      delivery_targets.each { |target| target.replace_delivery(**value) }
    end

    def events = store.event_log.read(path)
    def graph = store.event_log.contract.fetch("graph")
    def workflow = state.dig("config", "workflow_snapshot")
    def workflow_revision_id = state.dig("workflow_revision", "id").then { |rev| rev.nil? ? 1 : rev }

    def save!(proposed = state)
      check_writable!
      writes.synchronize do
        @state, @config = activity.append_state(proposed), nil
        state.tap { |saved| activity.flush(saved) }
      end
    end

    def check_writable!
      return unless Run.inspected?(path)
      check_cancelled!
      raise Error, "restored run is read-only and cannot be resumed here"
    end

    # Each of these reads the state it writes back, so no other thread may save in between.
    def update(**fields) = writes.synchronize { save!(state.merge(fields.transform_keys(&:to_s))) }

    def checkpoint(key, value:, &companion)
      writes.synchronize { update(runtime: state.fetch("runtime").merge(companion ? companion.call : {}, key => value)) }
    end

    def checkpoint_entry(section, key:, value:)
      writes.synchronize { checkpoint(section, value: state.fetch("runtime").fetch(section, {}).merge(key => value)) }
    end

    def lock(expected_revision: nil, &block) = WriterLock.new(self).synchronize(expected_revision, &block)
    def cancel(expected_revision: nil) = WriterLock.new(self).cancel(expected_revision)
    def cancel_requested? = WriterLock.new(self).requested?

    def expect!(revision)
      return if revision.nil? || state["revision"] == revision
      raise Error, "stale revision: expected #{revision}, current #{state['revision']}"
    end

    def answer(question_id, text:, expected_revision: nil, &after)
      RunAnswer.new(self).answer(question_id, text: text, expected_revision: expected_revision, &after)
    end

    def answer_batch(pairs, expected_revision: nil, &after)
      RunAnswer.new(self).answer_batch(pairs, expected_revision: expected_revision, &after)
    end

    def check_cancelled!
      raise Cancelled, "run cancelled" if state["status"] == "cancelled" || cancel_requested?
    end

    private

    attr_reader :adapters, :delivery_targets, :writes

    def activity = @activity ||= RunActivity.new(self)

    def build_coordinator
      built = store.coordinator(session: state.fetch("session"), **adapters.to_h)
      delivery_targets << built
      built
    end
  end
end
