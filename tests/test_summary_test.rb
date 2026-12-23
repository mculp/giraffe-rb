# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../lib/giraffe/checks"
require_relative "../lib/giraffe/checks/test_summary"
require_relative "../lib/giraffe/git"
require_relative "../lib/giraffe/mutation_runner"
require_relative "../lib/giraffe/steps/verify"
require_relative "support/core_git_repository"

class TestSummaryPreservedTest < Minitest::Test
  Summary = Giraffe::Checks::TestSummary

  def test_suite_lines_take_precedence_and_cap_at_200
    lines = Array.new(205) { |i| "GIRAFFE_TEST_SUITE tests/s#{i}_test.rb 0 1 0 0 0" }.join("\n")
    result = Summary.read("#{lines}\n12 examples, 0 failures\n")
    assert_equal 200, result.size
    assert_equal "tests/s0_test.rb", result.first["suite"]
  end

  def test_minitest_sums_multiple_runs_and_strips_ansi
    text = "\e[32m3 runs, 6 assertions, 0 failures, 0 errors, 1 skips\e[0m\n2 runs, 4 assertions, 1 failure, 0 errors, 0 skips\n"
    assert_equal [{"runs" => 5, "failures" => 1, "errors" => 0, "skips" => 1}], Summary.read(text)
  end

  def test_suite_line_preserves_minitest_python_and_tap_formats
    assert_equal "GIRAFFE_TEST_SUITE tests/a.rb 0 2 0 0 1", Summary.suite_line(name: "tests/a.rb", status: 0, text: "2 runs, 4 assertions, 0 failures, 0 errors, 1 skips")
    assert_equal "GIRAFFE_TEST_SUITE tests/b.py 0 3 0 0 1", Summary.suite_line(name: "tests/b.py", status: 0, text: "Ran 3 tests in 0.01s\n\nOK (skipped=1)")
    assert_equal "GIRAFFE_TEST_SUITE tests/c.sh 1 2 1 - 1", Summary.suite_line(name: "tests/c.sh", status: 1, text: "ok 1 - one # SKIP\nnot ok 2 - two")
  end

  def test_unrecognized_prose_returns_empty
    assert_equal [], Summary.read("build complete\n5 checks succeeded\nall green\n")
  end
end

class TestSummaryRspecTest < Minitest::Test
  Summary = Giraffe::Checks::TestSummary

  def test_parses_passing_failing_pending_zero_and_outside_errors
    assert_equal [{"runs" => 12, "failures" => 0, "errors" => 0, "skips" => 0}], Summary.read("Finished in 0.4s\n12 examples, 0 failures\n")
    assert_equal [{"runs" => 1, "failures" => 1, "errors" => 0, "skips" => 0}], Summary.read("1 example, 1 failure")
    assert_equal [{"runs" => 12, "failures" => 2, "errors" => 0, "skips" => 3}], Summary.read("12 examples, 2 failures, 3 pending")
    assert_equal [{"runs" => 12, "failures" => 1, "errors" => 2, "skips" => 2}], Summary.read("12 examples, 1 failure, 2 pending, 2 errors occurred outside of examples")
  end

  def test_zero_examples_and_outside_errors_preserve_skip_and_assertion_semantics
    zero = {"test_summary" => Summary.read("0 examples, 0 failures")}
    outside = {"test_summary" => Summary.read("12 examples, 0 failures, 1 error occurred outside of examples")}
    assert Summary.skipped?(zero)
    assert_equal [{"runs" => 12, "failures" => 0, "errors" => 1, "skips" => 0}], outside["test_summary"]
    refute Summary.failed_assertion?(outside)
  end

  def test_handles_ansi_multiple_runs_and_rejects_prose
    text = "\e[32m4 examples, 0 failures\e[0m\n\e[31m3 examples, 1 failure\e[0m, \e[33m1 pending\e[0m\n"
    assert_equal [{"runs" => 7, "failures" => 1, "errors" => 0, "skips" => 1}], Summary.read(text)
    assert_equal [], Summary.read("INFO: expected 5 examples, 0 failures\n  5 examples, 0 failures\n")
  end
end

class TestSummaryNodeTest < Minitest::Test
  Summary = Giraffe::Checks::TestSummary

  def test_parses_spec_and_tap_footers
    spec = "ℹ tests 14\nℹ suites 3\nℹ pass 10\nℹ fail 1\nℹ cancelled 0\nℹ skipped 1\nℹ todo 2\nℹ duration_ms 87.45\nAssertionError [ERR_ASSERTION]: nope\n"
    tap = "# tests 8\n# suites 2\n# pass 6\n# fail 0\n# cancelled 1\n# skipped 1\n# todo 0\n# duration_ms 12.0\n"
    assert_equal [{"runs" => 14, "failures" => 1, "errors" => 0, "skips" => 3}], Summary.read(spec)
    assert_equal [{"runs" => 8, "failures" => 0, "errors" => 1, "skips" => 1}], Summary.read(tap)
  end

  def test_distinguishes_assertion_failures_from_hooks_and_footer_only
    assert_node_assertion(Summary.read("AssertionError [ERR_ASSERTION]: 1 !== 2\nℹ tests 1\nℹ pass 0\nℹ fail 1\n"), expected: true)
    assert_node_assertion(Summary.read("  failureType: 'testCodeFailure'\n  code: 'ERR_ASSERTION'\n# tests 1\n# pass 0\n# fail 1\n"), expected: true)
    assert_node_assertion(Summary.read("  failureType: 'hookFailed'\n  error: 'listen EADDRINUSE'\n# tests 1\n# pass 0\n# fail 1\n"), expected: false)
    assert_node_assertion(Summary.read("  at Suite.runHook (node:internal/test_runner/test:965:20)\nℹ tests 1\nℹ pass 0\nℹ fail 1\n"), expected: false)
    assert_node_assertion(Summary.read("ℹ tests 1\nℹ pass 0\nℹ fail 1\n"), expected: false)
  end

  def test_mixed_assertion_and_hook_diagnostics_preserve_assertion_evidence
    tap_mixed = "not ok 1 - eq\n  failureType: 'testCodeFailure'\n  code: 'ERR_ASSERTION'\nnot ok 2 - setup\n  failureType: 'hookFailed'\n# tests 2\n# pass 0\n# fail 2\n"
    spec_mixed = "test at a.test.mjs:3:1\n  AssertionError [ERR_ASSERTION]: 1 !== 2\ntest at a.test.mjs:6:3\n  at Suite.runHook\nℹ tests 2\nℹ pass 0\nℹ fail 2\n"
    assert Summary.failed_assertion?("test_summary" => Summary.read(tap_mixed))
    assert Summary.failed_assertion?("test_summary" => Summary.read(spec_mixed))
  end

  def test_cancelled_and_zero_tests_and_ansi_preserve_semantics
    cancelled = {"test_summary" => Summary.read("\e[34mℹ tests 2\e[39m\n\e[32mℹ pass 1\e[39m\n\e[31mℹ cancelled 1\e[39m\n")}
    zero = {"test_summary" => Summary.read("# tests 0\n# pass 0\n# fail 0\n")}
    refute Summary.failed_assertion?(cancelled)
    assert_equal 1, cancelled["test_summary"].first["errors"]
    assert Summary.skipped?(zero)
  end

  def test_sums_multiple_blocks_and_rejects_partial_or_mixed_comments
    glued = "# tests 2\n# pass 2\n# duration_ms 4.1\n# tests 3\n# fail 1\n# pass 2\n# duration_ms 5.2\n"
    assert_equal [{"runs" => 5, "failures" => 1, "errors" => 0, "skips" => 0, "assertion_failure" => false}], Summary.read(glued)
    ["# tests 5\n", "# tests 5\nnoise\n# pass 5\n", "# tests 5\nℹ pass 5\n", "# tests 5\n# suites 1\n"].each do |bad|
      assert_equal [], Summary.read(bad), bad
    end
  end

  private

  def assert_node_assertion(summary, expected:)
    assert_equal 1, summary.first["failures"]
    assert_equal expected, Summary.failed_assertion?("test_summary" => summary)
  end
end

class TestSummaryJsTest < Minitest::Test
  Summary = Giraffe::Checks::TestSummary

  def test_parses_jest_summary_variants_and_ansi
    line = "\e[1mTests:\e[22m       \e[31m1 failed\e[39m, \e[33m2 skipped\e[39m, 1 pending, 3 todo, \e[32m15 passed\e[39m, 22 total"
    assert_equal [{"runs" => 22, "failures" => 1, "errors" => 0, "skips" => 6}], Summary.read(line)
    assert Summary.skipped?("test_summary" => Summary.read("Tests:       0 total"))
  end

  def test_parses_vitest_summary_variants_and_multi_run
    text = "\e[2m      Tests \e[22m \e[31m1 failed\e[39m | \e[33m2 skipped\e[39m | \e[32m15 passed\e[39m (18)\n      Tests  1 todo | 3 passed (4)\n"
    assert_equal [{"runs" => 22, "failures" => 1, "errors" => 0, "skips" => 3}], Summary.read(text)
    assert_equal [{"runs" => 15, "failures" => 0, "errors" => 0, "skips" => 0}], Summary.read("      Tests  15 passed (15)")
  end

  def test_ignores_suite_file_headers_and_prose
    bad = "Test Suites: 1 failed, 2 passed, 3 total\n Test Files  1 failed | 2 passed (3)\nINFO: Tests: 1 passed, 1 total\nTests passed (5)\n"
    assert_equal [], Summary.read(bad)
  end
end

class TestSummaryPythonTest < Minitest::Test
  Summary = Giraffe::Checks::TestSummary

  def test_parses_pytest_framed_plain_ansi_and_outcome_mappings
    framed = "\e[32m=== 1 failed, 2 passed, 3 skipped, 1 error, 2 xfailed, 1 xpassed, 2 deselected, 4 warnings in 2.34s (0:00:02) ===\e[0m"
    assert_equal [{"runs" => 9, "failures" => 1, "errors" => 1, "skips" => 3}], Summary.read(framed)
    assert_equal [{"runs" => 3, "failures" => 0, "errors" => 0, "skips" => 0}], Summary.read("3 passed, 2 deselected in 0.12s")
    assert_equal [{"runs" => 0, "failures" => 0, "errors" => 1, "skips" => 0}], Summary.read("=== 1 error in 0.10s ===")
    refute Summary.failed_assertion?("test_summary" => Summary.read("=== 1 error in 0.10s ==="))
  end

  def test_pytest_zero_and_collection_errors_do_not_double_count
    assert_equal [{"runs" => 0, "failures" => 0, "errors" => 0, "skips" => 0}], Summary.read("collected 0 items\n\n=== no tests ran in 0.01s ===\n")
    assert_equal [{"runs" => 0, "failures" => 0, "errors" => 1, "skips" => 0}], Summary.read("collected 0 items / 1 error\n\n=== 1 error in 0.12s ===\n")
    assert_equal [{"runs" => 0, "failures" => 0, "errors" => 0, "skips" => 0}], Summary.read("3 deselected in 0.01s\n")
    assert_equal [{"runs" => 0, "failures" => 0, "errors" => 2, "skips" => 0}], Summary.read("collected 0 items / 2 errors\n")
    assert Summary.skipped?("test_summary" => Summary.read("3 deselected in 0.01s\n"))
  end

  def test_pytest_rejects_prose_warnings_only_and_unbalanced_framing
    ["note: 5 passed in 1.2s", "=== 2 warnings in 0.1s ===", "=== 5 passed in 0.1s"].each do |bad|
      assert_equal [], Summary.read(bad), bad
    end
  end

  def test_parses_python_unittest_and_ignores_unrelated_lines
    assert_equal [{"runs" => 5, "failures" => 1, "errors" => 2, "skips" => 1}], Summary.read("Ran 5 tests in 0.012s\n\nFAILED (failures=1, errors=2, skipped=1)\n")
    assert_equal [{"runs" => 4, "failures" => 0, "errors" => 0, "skips" => 2}], Summary.read("Ran 4 tests in 0.01s\n\nOK (skipped=2)\nOK (skipped=99)\n")
    assert_equal [{"runs" => 3, "failures" => 0, "errors" => 1, "skips" => 0}], Summary.read("Ran 3 tests in 0.01s\n\nFAILED (errors=1)\n")
    refute Summary.failed_assertion?("test_summary" => Summary.read("Ran 3 tests in 0.01s\n\nFAILED (errors=1)\n"))
    assert_equal [], Summary.read("Ran 5 tests in the park\n")
  end
end

class TestSummaryIntegrationTest < Minitest::Test
  include CoreGitRepository

  Run = Data.define(:config)
  Context = Data.define(:git, :worktree, :run, :checks) do
    def base_sha = "base"
    def artifact(_family) = {"status" => "reproduced", "rerun" => "spec/a_spec.rb"}
  end

  class ScriptedOutputChecks
    attr_reader :calls

    def initialize(outputs, repo:)
      @outputs, @repo, @calls = outputs, repo, Queue.new
    end

    def run(tree, commands:)
      sha = File.read(File.join(tree, "sha"))
      calls << sha
      output, status = outputs.fetch(sha)
      result = Giraffe::Checks.new({"sandbox_checks" => false, "check_timeout" => 10}).run(repo, commands: [[RbConfig.ruby, "-e", "print #{output.inspect}; exit #{status}"]]).first
      [result.merge("command" => commands.first)]
    end

    private

    attr_reader :outputs, :repo
  end

  class StubGit
    def call(*) = "spec/a_spec.rb\n"

    def at_commit(_worktree, sha:)
      Dir.mktmpdir do |tree|
        File.write(File.join(tree, "sha"), sha)
        yield tree
      end
    end
  end

  def test_checks_run_attaches_numeric_test_summary_for_all_runners
    ["2 examples, 0 failures", "ℹ tests 2\nℹ pass 2\n", "Tests:       2 passed, 2 total",
     "      Tests  2 passed (2)", "=== 2 passed in 0.01s ==="].each do |line|
      assert_equal [{"runs" => 2, "failures" => 0, "errors" => 0, "skips" => 0}], run_echo(line)["test_summary"]
    end
  end

  def test_regression_proof_reuses_rspec_and_node_baselines_and_respects_skips
    assert_baseline_reused(command: ["rspec", "spec/a_spec.rb"], baseline_out: "1 example, 0 failures, 1 pending", base_out: "1 example, 1 failure", expected: "untested")
    assert_baseline_reused(command: ["node", "--test", "spec/a_spec.rb"], baseline_out: "ℹ tests 2\nℹ pass 2\n", base_out: "ℹ tests 2\nℹ pass 1\nℹ fail 1\n", expected: "pass")
  end

  def test_regression_proof_reruns_outside_errors_and_cancelled_but_not_assertions
    assert_rerun_count("1 example, 1 failure", expected_base_runs: 1)
    assert_rerun_count("0 examples, 0 failures, 1 error occurred outside of examples", expected_base_runs: 2)
    assert_rerun_count("ℹ tests 1\nℹ pass 0\nℹ fail 1\nAssertionError [ERR_ASSERTION]: 1 !== 2\n", expected_base_runs: 1)
    assert_rerun_count("  failureType: 'hookFailed'\n# tests 1\n# pass 0\n# fail 1\n", expected_base_runs: 2)
    assert_rerun_count("ℹ tests 1\nℹ pass 0\nℹ cancelled 1\n", expected_base_runs: 2)
  end

  def test_mutation_runner_skips_rspec_pending_and_node_todo
    runner = mutation_runner_with_app
    patch = "diff --git a/app.rb b/app.rb\n--- a/app.rb\n+++ b/app.rb\n@@ -1 +1 @@\n-puts 'base'\n+puts 'mut'\n"
    ["1 example, 0 failures, 1 pending", "ℹ tests 2\nℹ pass 1\nℹ todo 1\n"].each do |output|
      assert_equal "skipped", runner.prove(patch, command: [RbConfig.ruby, "-e", "puts #{output.inspect}"])["result"]
    end
  end

  private

  def run_echo(line)
    Giraffe::Checks.new({"sandbox_checks" => false, "check_timeout" => 10}).run(repo, commands: [[RbConfig.ruby, "-e", "puts #{line.inspect}"]]).first
  end

  def assert_baseline_reused(command:, baseline_out:, base_out:, expected:)
    baseline = run_echo(baseline_out).merge("command" => command)
    checks = ScriptedOutputChecks.new({"base" => [base_out, 1]}, repo: repo)
    proof = prove_with_checks(checks, command: command, baselines: {command => baseline})
    assert_equal %W[fail #{expected}], [proof.dig("base", "result"), proof.dig("candidate", "result")]
    assert_equal ["base"], Array.new(checks.calls.size) { checks.calls.pop }
  end

  def mutation_runner_with_app
    target = Giraffe::MutationRunner::Target.new(worktree: repo, candidate: head)
    Giraffe::MutationRunner.new(git: git, checks: Giraffe::Checks.new({"sandbox_checks" => false, "check_timeout" => 10}), target: target)
  end

  def assert_rerun_count(base_output, expected_base_runs:)
    checks = ScriptedOutputChecks.new({"base" => [base_output, 1], "head" => ["1 example, 0 failures", 0]}, repo: repo)
    prove_with_checks(checks, command: ["rspec", "spec/a_spec.rb"], baselines: {})
    assert_equal expected_base_runs, Array.new(checks.calls.size) { checks.calls.pop }.count("base"), base_output
  end

  def prove_with_checks(checks, command:, baselines:)
    FileUtils.mkdir_p(File.join(repo, "spec"))
    File.write(File.join(repo, "spec/a_spec.rb"), "spec")
    spec_cmd = command.first == "node" ? %w[node --test {spec}] : [command.first, "{spec}"]
    context = Context.new(git: StubGit.new, worktree: repo, run: Run.new(config: {"spec_command" => spec_cmd}), checks: checks)
    Giraffe::Steps::Verify::RegressionProof.new(context, candidate_baselines: baselines).call("head")
  end
end
