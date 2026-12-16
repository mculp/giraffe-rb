# frozen_string_literal: true

require_relative "progress"
require_relative "settings"
require_relative "validation"
require_relative "../run_state"

module Giraffe
  module Workflows
    # This also runs for coordinate.rb. An operator calling the lower-level
    # coordinator cannot take out a core lease across an unsatisfied gate.
    module Admission
      def self.check!(path, id, stage, graph)
        state = latest(path, id)
        plan = state.dig("config", "workflow_snapshot")
        enforce(state, plan, stage, graph) if plan
      rescue Error, SystemCallError, JSON::ParserError, KeyError => e
        block_given? ? yield(e.message) : raise
      end

      def self.enforce(state, plan, stage, graph)
        Settings.verify!(plan, config: state.fetch("config"))
        # Refuse a stored plan the editor would reject, even when it is pinned and its digest is intact.
        Validation.new(state.fetch("config")).plan!(plan)
        return if %w[PUBLISH DONE].include?(plan["finish"]) && !Contract.stages(plan["finish"]).include?(stage)
        Progress.new(state, graph).assert_ready!(stage)
      end

      CACHE_LIMIT = 16

      def self.latest(path, id)
        raw = read_journal(path)
        cached_state([id, raw]) { RunState.latest(raw.each_line.map { |line| JSON.parse(line) }, id) }
      end

      def self.read_journal(path)
        File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |file|
          raise Invalid, "Invalid workflow journal." unless file.stat.file?
          file.flock(File::LOCK_SH)
          file.read
        end
      end

      def self.cached_state(key, &parse)
        (@cache_lock ||= Mutex.new).synchronize { lookup_or_store(key, &parse) }
      end

      def self.lookup_or_store(key)
        cache = (@cache ||= {})
        return cache[key] if cache.key?(key)
        cache.clear if cache.size >= CACHE_LIMIT
        cache[key] = yield
      end
    end
  end
end
