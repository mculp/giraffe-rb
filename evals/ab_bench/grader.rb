# frozen_string_literal: true

require "rbconfig"
require_relative "command_exec"

module GiraffeAbBench
  # Overlays authoritative grade_tests from solution_sha and runs Minitest to produce objective scores.
  class Grader
    SUMMARY = /(\d+)\s+runs?,\s+(\d+)\s+assertions?,\s+(\d+)\s+failures?,\s+(\d+)\s+errors?/
    Result = Data.define(:passed, :tests_run, :assertions, :failures, :output)

    def initialize(worktree_manager:, exec: CommandExec.new, timeout: 60)
      @worktree_manager, @exec, @timeout = worktree_manager, exec, timeout
    end

    def grade(worktree:, task:)
      worktree_manager.overlay_files(worktree: worktree, sha: task.fetch("solution_sha"), paths: task.fetch("grade_tests"))
      results = task.fetch("grade_tests").map { |path| run_test_file(worktree: worktree, path: path) }
      aggregate(results)
    end

    def parse_summary(text)
      match = text.to_s.scan(SUMMARY).last
      return [0, 0, 1] unless match
      runs, assertions, failures, errors = match.map(&:to_i)
      [runs, assertions, failures + errors]
    end

    private

    attr_reader :worktree_manager, :exec, :timeout

    def run_test_file(worktree:, path:)
      argv = [RbConfig.ruby, "-Ilib", "-Itests", path]
      exec.capture(argv, cwd: worktree, env: {"GIT_CONFIG_GLOBAL" => "/dev/null"}, options: {timeout: timeout})
    end

    def aggregate(results)
      counts = results.map { |res| count_row(res) }
      runs, assertions, failures = [0, 1, 2].map { |idx| counts.sum { |row| row[idx] } }
      passed = results.all? { |res| res.status.zero? && !res.timed_out } && runs.positive? && failures.zero?
      Result.new(passed: passed, tests_run: runs, assertions: assertions, failures: failures, output: combined_output(results))
    end

    def count_row(res)
      runs, assertions, failures = parse_summary("#{res.stdout}\n#{res.stderr}")
      failures = [failures, 1].max unless res.status.zero?
      [runs, assertions, failures]
    end

    def combined_output(results)
      results.map { |res| "#{res.stdout}\n#{res.stderr}".strip }.join("\n---\n")
    end
  end
end
