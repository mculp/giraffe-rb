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
        Settings.verify!(plan, state.fetch("config"))
        # Refuse a stored plan the editor would reject, even when it is pinned and its digest is intact.
        Validation.new(state.fetch("config")).plan!(plan)
        return if %w[PUBLISH DONE].include?(plan["finish"]) && !Contract.stages(plan["finish"]).include?(stage)
        Progress.new(state, graph).assert_ready!(stage)
      end

      def self.latest(path, id)
        File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |file|
          raise Invalid, "Invalid workflow journal." unless file.stat.file?
          file.flock(File::LOCK_SH)
          RunState.latest(file.each_line.map { |line| JSON.parse(line) }, id)
        end
      end
    end
  end
end
