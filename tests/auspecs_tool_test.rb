# frozen_string_literal: true

require "minitest/autorun"
require "rbconfig"
require "securerandom"
require_relative "../lib/giraffe/control"
require_relative "../lib/giraffe/checks"
require_relative "../lib/giraffe/workflows/gate"
require_relative "support/auspecs_fixture"
require_relative "support/core_tool_fixture"

# Registers the script the way docs/auspecs.md says to, and runs it as the selector ahead of a linked test runner.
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
    selector = [RbConfig.ruby, SCRIPT, "--config", audit, "--base", "HEAD~1"]
    {"Selector" => tool(selector, inputs: [], outputs: %w[tests fallback reason]).merge("role" => "selector"),
     "Spec runner" => tool([RbConfig.ruby, "-rjson", "-e", RUNNER, "--"], inputs: ["tests"], outputs: %w[ran pass])}
  end

  def tool(argv, inputs:, outputs:)
    {"version" => "1", "argv" => argv, "inputs" => inputs, "outputs" => outputs,
     "capabilities" => {"network" => false, "writes" => false}, "limits" => {"timeout_seconds" => 30, "max_output_bytes" => 200_000}}
  end
end
