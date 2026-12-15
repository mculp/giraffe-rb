# frozen_string_literal: true

require_relative "backends"
require_relative "local_store"
require_relative "run_state"

module Giraffe
  # The destination a run's remote is actually writing to, checked against the backend and context the run froze at
  # start (revision 1 of its state journal). Editing giraffe.json affects only new runs, and mutating a later state
  # revision or pointing a writer at another context cannot redirect a retry.
  module CurrentDestination
    # The settings a built backend writes to. Every backend names its own destination publicly.
    def self.settings(backend) = backend.settings

    # Builds the live guard for a run on disk. Before the first state row lands, `fallback` stands in only on ENOENT.
    def self.for_run(path, run_id, backend, fallback)
      frozen = -> { RunState.initial(LocalStore.read_states(path), run_id).fetch("config") }
      guard(frozen, backend, fallback: fallback)
    end

    # Whether `backend` still writes to the destination the run froze at start.
    def self.guard(frozen, backend, fallback: nil)
      lambda do
        recorded = frozen.respond_to?(:call) ? read(frozen, fallback) : frozen
        recorded["store"] == "mirrored" && Backends::Home.for(settings(backend)).named_by?(recorded)
      end
    end

    def self.read(source, fallback)
      source.call
    rescue Errno::ENOENT
      raise if fallback.nil?
      fallback
    end
    private_class_method :read
  end
end
