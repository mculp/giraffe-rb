# frozen_string_literal: true

require "rbconfig"
require_relative "artifacts"
require_relative "engine"
require_relative "grader"
require_relative "row"
require_relative "run_metrics"
require_relative "trial_settings"
require_relative "workspace"

module Giraffe
  module Eval
    # One arm's run of one task in a fresh workspace, graded before the workspace goes.
    class Trial
      def initialize(source, grader:, out_dir:, timeout: nil)
        @source, @grader, @timeout = source, grader, timeout
        @artifacts, @engine = Artifacts.new(out_dir), Engine.new
      end

      # +seat+ is the side ("a" or "b") and its arm.
      def call(task, seat:, allowance:)
        side, arm = seat
        fields = attempt(task, arm: arm, allowance: allowance, name: "#{task.id}-#{side}")
        Row.build(task_id: task.id, side: side, arm: arm.name, **fields)
      end

      private

      attr_reader :source, :timeout, :engine, :artifacts, :grader

      # A trial that breaks is a row of its own; the others still run. Its spend is unknown, so all of it counts.
      def attempt(task, arm:, allowance:, name:)
        Workspace.open(source, sha: task.base_sha) { |workspace| run(task, arm: arm, workspace: workspace, limits: {allowance: allowance, name: name}) }
      rescue StandardError => e
        {status: "error", error: Command.tail(e.message), reserved_usd: allowance}
      end

      def run(task, arm:, workspace:, limits:)
        settings = arm.settings(TrialSettings.new(task, workspace: workspace).to_h(budget: limits.fetch(:allowance), timeout: timeout))
        started = now
        error = engine.start(settings, ticket: task.ticket, directory: workspace.root)
        measure(task, workspace: workspace, limits: limits).merge(ending(error, seconds: now - started))
      end

      # A run the bench had to stop says so, whatever its journal last recorded.
      def ending(error, seconds:)
        {wall_seconds: seconds.round(3), error: error, status: ("timeout" if error == "timeout")}.compact
      end

      # With no journal the spend is unknown, so the whole allowance counts.
      def measure(task, workspace:, limits:)
        metrics = RunMetrics.find(workspace.runs_dir)
        return {status: "not_started", reserved_usd: limits.fetch(:allowance)} unless metrics
        artifacts.keep(metrics, name: limits.fetch(:name), base_sha: task.base_sha)
        metrics.to_h.merge(passed: solved?(task, directory: metrics.worktree))
      end

      def solved?(task, directory:) = File.directory?(directory) && grader.outcome(directory, task: task) == "passed"

      def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
