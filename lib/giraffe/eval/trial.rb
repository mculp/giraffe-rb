# frozen_string_literal: true

require "rbconfig"
require_relative "artifacts"
require_relative "compliance_grader"
require_relative "engine"
require_relative "grader"
require_relative "row"
require_relative "run_metrics"
require_relative "trace_analyzer"
require_relative "trial_settings"
require_relative "vanilla_runner"
require_relative "workspace"

module Giraffe
  module Eval
    # One arm's run of one task in a fresh workspace, compliance-graded and held-out-graded before the workspace goes.
    class Trial
      def initialize(source, grader:, out_dir:, options: {})
        @source, @grader, @timeout = source, grader, options[:timeout]
        @artifacts, @engine = Artifacts.new(out_dir), Engine.new
        given = options.compact
        @vanilla_runner = given.fetch(:vanilla_runner) { VanillaRunner.new(out_dir: out_dir, artifacts: @artifacts) }
        @compliance = given.fetch(:compliance) { ComplianceGrader.new(sandbox: true) }
      end

      attr_reader :vanilla_runner, :compliance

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
        return run_vanilla(task, settings: settings, workspace: workspace, name: limits.fetch(:name)) if arm.vanilla?
        run_giraffe(task, settings: settings, workspace: workspace, limits: limits)
      end

      def run_giraffe(task, settings:, workspace:, limits:)
        started = now
        error = engine.start(settings, ticket: task.ticket, directory: workspace.root)
        measure_giraffe(task, workspace: workspace, limits: limits).merge(ending(error, seconds: now - started))
      end

      def run_vanilla(task, settings:, workspace:, name:)
        result = vanilla_runner.call(task, settings: settings, workspace: workspace, name: name)
        trace = TraceAnalyzer.from_vanilla(result[:trace])
        result[:metrics].merge(grade_candidate(result[:worktree], task: task, trace: trace))
      end

      # A run the bench had to stop says so, whatever its journal last recorded.
      def ending(error, seconds:)
        {wall_seconds: seconds.round(3), error: error, status: ("timeout" if error == "timeout")}.compact
      end

      # With no journal the spend is unknown, so the whole allowance counts.
      def measure_giraffe(task, workspace:, limits:)
        metrics = RunMetrics.find(workspace.runs_dir)
        return {status: "not_started", reserved_usd: limits.fetch(:allowance)} unless metrics
        artifacts.keep(metrics, name: limits.fetch(:name), base_sha: task.base_sha)
        trace = TraceAnalyzer.from_giraffe(metrics.journal)
        metrics.to_h.merge(grade_candidate(metrics.worktree, task: task, trace: trace))
      end

      def grade_candidate(directory, task:, trace:)
        report = File.directory?(directory) ? compliance.evaluate(directory, task: task, trace: trace, source: source) : empty_compliance(trace)
        ComplianceGrader.finalize(report, held_out_passed: solved?(task, directory: directory))
      end

      def empty_compliance(trace)
        {reproduced_before_fix: !!trace[:reproduced_before_fix], ran_tests_after_final_edit: !!trace[:ran_tests_after_final_edit],
         ran_lint_or_style: !!trace[:ran_lint_or_style], rubocop_clean: false, rubocop_offenses: 0,
         sandi_clean: false, sandi_offenses: 0, base_tests_clean: false, scope_clean: false,
         changed_files_count: 0, unexpected_files: [], skipped_steps: ComplianceGrader::STEP_KEYS.dup,
         skipped_steps_count: ComplianceGrader::STEP_KEYS.size}
      end

      def solved?(task, directory:) = File.directory?(directory) && grader.outcome(directory, task: task) == "passed"

      def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
