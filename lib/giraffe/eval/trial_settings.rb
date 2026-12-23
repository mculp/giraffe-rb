# frozen_string_literal: true

require "rbconfig"

module Giraffe
  module Eval
    # What the bench fixes about a trial's config. The per-call ceiling is the task's, whatever is left of the
    # bench's cap, so an arm that validates also launches; each call is still held to the run's budget.
    # VERIFY runs the task's tests as they were at base_sha, which
    # is what a developer would have had; the solution's versions are only for grading.
    class TrialSettings
      def initialize(task, workspace:)
        @task, @workspace = task, workspace
      end

      def to_h(budget:, timeout: nil)
        places.merge(commands).merge("run_budget_usd" => budget, "max_run_seconds" => timeout || task.timeout_sec,
                                     "call_budget_usd" => task.max_cost_usd)
      end

      private

      attr_reader :task, :workspace

      def places
        {"repo" => workspace.repo, "runs_dir" => workspace.runs_dir, "base" => task.base_sha, "pr_base" => "main",
         "store" => "local"}
      end

      def commands
        existing = task.grade_tests.select { |path| File.file?(File.join(workspace.repo, path)) }
        {"checks" => [["git", "diff", "--check", task.base_sha]] + existing.map { |path| task.test_argv(path, ruby: RbConfig.ruby) },
         "spec_command" => task.test_argv("{spec}", ruby: RbConfig.ruby)}
      end
    end
  end
end
