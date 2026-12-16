# frozen_string_literal: true

require_relative "backends"
require_relative "local_store"
require_relative "run_state"

module Giraffe
  # A later configuration edit cannot redirect a writer to a destination other than the
  # one the run froze at its first state revision.
  module CurrentDestination
    Run = Data.define(:path, :run_id, :backend, :fallback)
    Target = Data.define(:frozen, :backend)

    def self.settings(backend) = backend.settings

    def self.for_run(*args)
      run = Run.new(*args)
      initial = -> { RunState.initial(LocalStore.read_states(run.path), id: run.run_id).fetch("config") }
      guard(initial, run.backend, fallback: run.fallback)
    end

    def self.guard(*args, fallback: nil)
      target = Target.new(*args)
      frozen = target.frozen
      source = frozen.respond_to?(:call) ? frozen : -> { frozen }
      -> { matches?(read(source, fallback: fallback), backend: target.backend) }
    end

    def self.matches?(recorded, backend:)
      recorded["store"] == "mirrored" && Backends::Home.for(settings(backend)).named_by?(recorded)
    end

    def self.read(source, fallback:)
      source.call
    rescue Errno::ENOENT
      raise if fallback.nil?
      fallback
    end
    private_class_method :matches?, :read
  end
end
