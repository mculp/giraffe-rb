# frozen_string_literal: true

require "minitest/autorun"
require "rbconfig"
require "securerandom"
require_relative "../lib/giraffe/control"
require_relative "../lib/giraffe/checks"
require_relative "../lib/giraffe/workflows/gate"
require_relative "support/auspecs_fixture"
require_relative "support/core_tool_fixture"

# Registers the selector the way docs/auspecs.md says to, ahead of a linked test runner.
class AuspecsToolTest < Minitest::Test
  include CoreToolFixture
  include AuspecsFixture

  SCRIPT = File.expand_path("../scripts/auspecs_selector.rb", __dir__)
  RUNNER = 'arg = ARGV.first.to_s[/\A--tests=(.*)/m, 1]; ' \
           'puts JSON.generate("ran" => arg ? JSON.parse(arg) : Dir["test/*_test.rb"].sort, "pass" => true)'

  def test_a_plan_narrows_the_linked_runner_and_keeps_the_required_check
    install_plan(plan)
    ran = run_chain
    assert_equal "applied", ran["selection"]["status"]
    assert_equal TESTS.first(2), ran["outputs"]["ran"]
    assert_equal [0], exit_codes(ran)
  end

  def test_a_fallback_runs_everything_and_keeps_the_required_check
    install_plan(plan(mode: "full", fallback: [{"code" => "lockfile"}]))
    ran = run_chain
    assert_equal "selection_empty", ran["selection"]["reason_code"]
    assert_equal TESTS, ran["outputs"]["ran"]
    assert_equal [0], exit_codes(ran)
  end

  def test_the_selector_record_keeps_the_reason_for_a_fallback
    install("auspecs", body: "exit 4")
    run = tool_run
    gate(run, node: auspecs_node)
    assert_equal({"tests" => [], "fallback" => true, "reason" => "planner_failed: exit 4"}, record(run, node: auspecs_node)["outputs"])
  end

  def test_a_red_required_check_stops_the_runner_under_a_narrowed_plan
    install_plan(plan)
    error = assert_raises(Giraffe::Error) { run_chain(required: "exit 1") }
    assert_match(/required_checks_failed/, error.message)
  end

  def test_a_wrong_call_answers_with_the_full_suite
    [[], ["--config"], ["--config", audit, "extra"], ["--config", audit, "--timeout", "soon"], ["--conf", audit]].each do |argv|
      answer = call_script(argv)
      assert_equal [[], true], answer.values_at("tests", "fallback")
      assert_match(/\Ainvalid_request: /, answer["reason"])
    end
  end

  private

  def audit = File.join(tree, "auspex.json")

  def services
    checks = Giraffe::Checks.new({"sandbox_checks" => RUBY_PLATFORM.include?("darwin"), "check_timeout" => 15})
    Services.new(FakeGit.new, checks)
  end

  def call_script(argv)
    output, status = Open3.capture2(RbConfig.ruby, SCRIPT, *argv, chdir: tree)
    assert_predicate status, :success?
    JSON.parse(output)
  end

  def exit_codes(ran) = ran["required_checks"].map { |row| row["exit_code"] }

  def run_chain(**options)
    run = tool_run(**options)
    gate(run, node: auspecs_node)
    gate(run, node: specs_node)
    record(run, node: specs_node)
  end

  # The gate finds the candidate in the run directory's worktree.
  def tool_run(required: "exit 0")
    File.symlink(tree, File.join(home, "worktree"))
    config = {"checks" => [["/bin/sh", "-c", required]], "workflow_tools" => tools}
    FakeRun.new(home, config: config).tap { |run| run.use([auspecs_node, specs_node]) }
  end

  def auspecs_node = selector_node.merge("inputs" => {})

  def tools
    selector = %w[giraffe-auspecs-selector --config auspex.json --base HEAD~1]
    {"Selector" => tool(selector, inputs: [], outputs: %w[tests fallback reason]).merge("role" => "selector"),
     "Spec runner" => tool([RbConfig.ruby, "-rjson", "-e", RUNNER, "--"], inputs: ["tests"], outputs: %w[ran pass])}
  end

  def tool(argv, inputs:, outputs:)
    {"version" => "1", "argv" => argv, "inputs" => inputs, "outputs" => outputs,
     "capabilities" => {"network" => false, "writes" => false}, "limits" => {"timeout_seconds" => 30, "max_output_bytes" => 200_000}}
  end
end

# Checks exact flag parsing and --help output across supported Ruby versions (including Ruby 3.3 OptionParser).
class AuspecsCliTest < Minitest::Test
  include AuspecsFixture

  EXECUTABLE = File.expand_path("../bin/giraffe-auspecs-selector", __dir__)

  def test_help_prints_usage_and_exits_zero
    [["--help"], ["--config", audit, "--help"]].each { |argv| assert_usage(argv) }
  end

  def test_unknown_and_abbreviated_flags_fall_back_with_invalid_request
    [["--hel"], ["--version"], ["-h"], ["--unknown"], ["--help=1"], ["--conf", audit], ["--config", audit, "--", "extra"]].each do |argv|
      answer = run_json(argv)
      assert_equal [[], true], answer.values_at("tests", "fallback")
      assert_match(/\Ainvalid_request: /, answer["reason"])
    end
  end

  def test_inline_flag_values_work_and_help_as_a_value_is_not_treated_as_usage
    install_plan(plan)
    assert_equal TESTS.first(2), run_json(["--config=#{audit}", "--base=HEAD~1"]).fetch("tests").map { |row| row.fetch("path") }
    assert_match(/\Aaudit_invalid: /, run_json(["--config", "--help", "--base=HEAD~1"]).fetch("reason"))
  end

  private

  def assert_usage(argv)
    stdout, stderr, status = Open3.capture3(EXECUTABLE, *argv, chdir: tree)
    assert_predicate status, :success?
    assert_empty stderr
    assert_match(/\AUsage:/, stdout)
    assert_includes stdout, "--config VALUE"
  end

  def run_json(argv)
    stdout, stderr, status = Open3.capture3(EXECUTABLE, *argv, chdir: tree)
    assert_predicate status, :success?, stderr
    JSON.parse(stdout)
  end
end
