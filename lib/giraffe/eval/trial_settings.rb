# frozen_string_literal: true

require "rbconfig"

module Giraffe
  module Eval
    # What the bench fixes about a trial's config. The per-call ceiling is the task's, whatever is left of the
    # bench's cap, so an arm that validates also launches; each call is still held to the run's budget.
    # VERIFY runs the task's test files as the candidate leaves them, and the repository's own style tools on the Ruby
    # it changed; the solution's tests are only for grading.
    class TrialSettings
      # Each style tool a pinned commit may be set up for, by the configuration it needs. Both run from its bundle.
      STYLE = {"rubocop" => ".rubocop.yml", "sandi" => ".sandi.yml"}.freeze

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
        {"checks" => [["ruby", workspace.style_script, "whitespace", task.base_sha], *test_checks, *style_checks],
         "spec_command" => task.test_argv("{spec}", ruby: RbConfig.ruby)}
      end

      def test_checks
        task.grade_tests.select { |path| file?(path) }.map { |path| task.test_argv(path, ruby: RbConfig.ruby) }
      end

      # Offline by construction, and said so on the evidence.
      def style_checks
        return [] unless file?("Gemfile")
        STYLE.select { |_tool, settings| file?(settings) }.keys.map do |tool|
          ["env", "-u", "OPENROUTER_API_KEY", "bundle", "exec", "ruby", workspace.style_script, tool, task.base_sha]
        end
      end

      def file?(path) = File.file?(File.join(workspace.repo, path))
    end
  end
end
