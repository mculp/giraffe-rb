# frozen_string_literal: true

require_relative "gate"

module Giraffe
  module Workflows
    class Schedule
      attr_reader :stages

      def initialize(run, services)
        @run, @services, @plan = run, services, run.workflow
        @stages = @plan ? Contract.stages(@plan["finish"]) : Contract::STAGES
        raise Invalid, "The pinned workflow requires a different engine." if @plan && @plan["contract"] != Contract::SIGNATURE
      end

      def options(node) = @plan&.dig("settings", node) || {}

      # A shorter workflow ends only when the normal coordinator admits
      # the next stage. A failed VERIFY must still return to BUILD.
      def finished?(projection)
        return published?(projection) if @stages.last == "PUBLISH"
        successor = Contract::STAGES[@stages.size]
        projection["runnable"].include?(successor) && projection["open_attempts"].empty?
      end

      def finish = @run.update(status: Contract::GOALS.fetch(@stages.last))

      def next_attempt(projection)
        projection["open_attempts"].find { |row| @stages.include?(row["node"]) } || start_next(projection)
      end

      private

      # The event alone is insufficient after an interruption. Finalization
      # requires the same closed attempt and candidate that a reader sees.
      def published?(projection)
        return false if projection.dig("external", "pr", "state") == "not_published"
        return true if @run.coordinator.recorded_view["publication"]
        raise Invalid, "Publish has no matching draft record for this commit"
      end

      def start_next(projection)
        node = @stages.find { |name| projection["runnable"].include?(name) }
        raise Error, "no supported runnable step; inspect coordinator status" unless node
        return if prepare(node)
        protected = @run.coordinator.policy.dig("nodes", node, "mutation_guard")
        @run.coordinator.start(node, worktree: protected ? File.join(@run.directory, "worktree") : nil)
      end

      def prepare(stage)
        return unless @plan && @plan["nodes"].any? { |node| node["before"] == stage }
        progress = Progress.new(@run.state, @run.coordinator.snapshot)
        gate = progress.pending(stage)
        perform(gate, progress) if gate
      end

      def perform(node, progress)
        Gate.new(@run, @services, node, progress).execute
        @run.sync
        true
      end
    end
  end
end
