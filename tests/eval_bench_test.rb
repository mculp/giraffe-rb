# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "stringio"
require "tmpdir"
require_relative "support/eval_bench_fixture"

class EvalBenchSuiteTest < Minitest::Test
  include EvalBenchFixture

  def test_the_shipped_suite_pins_five_public_tasks
    tasks = Giraffe::Eval::Suite.load(File.join(ROOT, "evals", "ab_suite.json")).tasks
    assert_equal 5, tasks.size
    assert tasks.all? { |task| task.max_cost_usd <= 2.0 && task.timeout_sec <= 900 && task.base_sha != task.solution_sha }
  end

  def test_a_bad_task_row_is_refused_before_anything_runs
    [{"base_sha" => "main"}, {"grade_tests" => ["../escape_test.rb"]}, {"max_cost_usd" => 0}, {"prompt" => " "}].each do |bad|
      assert_raises(Giraffe::Error, bad.inspect) { Giraffe::Eval::Suite.new(suite_data.tap { |data| data["tasks"][0].merge!(bad) }).validate! }
    end
  end

  def test_unknown_task_ids_are_refused
    suite = Giraffe::Eval::Suite.new(suite_data).validate!
    assert_equal ["greet"], suite.select(["all"]).map(&:id)
    assert_raises(Giraffe::Error) { suite.select(["nope"]) }
  end
end

class EvalBenchArmTest < Minitest::Test
  include EvalBenchFixture

  def test_every_preset_compiles_and_stops_after_verify
    Giraffe::Eval::Presets::ALL.each_key do |name|
      arm = Giraffe::Eval::Arm.resolve(name)
      arm.validate!(places)
      assert_equal "VERIFY", arm.settings(places).dig("workflow", "finish"), name
    end
  end

  def test_claude_effort_presets_pin_their_level
    models = %w[sonnet56-medium sonnet56-high].map { |name| Giraffe::Eval::Arm.resolve(name).settings(places)["model"] }
    assert_equal ["claude-sonnet-5-6[medium]", "claude-sonnet-5-6[high]"], models
    assert_raises(Giraffe::Error) { Giraffe::Eval::Arm.new(name: "x", overrides: {"model" => "sonnet[huge]"}).validate!(places) }
  end

  def test_an_arm_file_cannot_publish_outspend_or_grade_itself
    assert_raises(Giraffe::Error) { Giraffe::Eval::Arm.resolve(arm_file("greedy", overrides: {"run_budget_usd" => 500})) }
    assert_raises(Giraffe::Error) { Giraffe::Eval::Arm.resolve(arm_file("own-checks", overrides: {"checks" => [["true"]]})) }
    arm = Giraffe::Eval::Arm.resolve(arm_file("publisher", overrides: {"workflow" => {"finish" => "DONE"}}))
    assert_equal "VERIFY", arm.settings(places).dig("workflow", "finish")
  end
end

class EvalBenchGitTest < Minitest::Test
  include EvalBenchFixture

  def test_the_checkout_is_at_the_pin_without_the_solution_and_leaves_the_source_alone
    before = refs_and_worktrees
    Giraffe::Eval::Workspace.open(source, sha: base_sha) { |workspace| assert_pinned(workspace.repo) }
    assert_equal before, refs_and_worktrees
  end

  private def refs_and_worktrees = git(repo, "for-each-ref") + git(repo, "worktree", "list")

  private def assert_pinned(checkout)
    assert_equal base_sha, git(checkout, "rev-parse", "HEAD")
    refute Giraffe::Eval::Source.new(checkout).commit?(solution_sha)
  end

  def test_the_workspace_is_removed_when_the_trial_raises
    assert_raises(RuntimeError) { Giraffe::Eval::Workspace.open(source, sha: base_sha) { raise "boom" } }
    assert_raises(Giraffe::Error) { Giraffe::Eval::Workspace.open(source, sha: "0" * 40) { flunk } }
    assert_empty leftovers
  end

  def test_dry_run_verifies_red_then_green_and_writes_both_scorecards
    assert_equal 0, bench("--arm-a", "self-review", "--arm-b", "adversarial-review", "--dry-run")
    card = scorecard
    assert_equal ["dry_run", true, false, true], [card["mode"], card["verified"], *card["checks"][0].values_at("base_passed", "solution_passed")]
    assert_includes File.read(File.join(out_dir, "scorecard.md")), "Every pin verified"
    assert_empty leftovers
  end

  def test_dry_run_fails_on_a_pin_that_proves_nothing
    data = suite_data.tap { |suite| suite["tasks"][0]["base_sha"] = solution_sha }
    assert_equal 1, bench("--arm-a", "self-review", "--arm-b", "self-review", "--dry-run", suite: write_json("flat.json", data: data))
    refute scorecard.fetch("verified")
  end

  def test_a_spent_cap_skips_the_rest
    assert_equal 0, bench("--arm-a", "self-review", "--arm-b", "adversarial-review", "--max-cost-usd", "0.01")
    assert_equal %w[skipped_budget skipped_budget], scorecard.fetch("rows").map { |row| row["status"] }
    assert_equal "none", scorecard.dig("comparison", "winner")
    assert_includes File.read(File.join(out_dir, "scorecard.md")), "Winner: none"
  end

  def test_a_bad_command_line_exits_two
    assert_equal 2, capture_refusal { bench("--arm-a", "self-review") }
    assert_equal 2, capture_refusal { bench("--arm-a", "nope", "--arm-b", "self-review") }
  end
end

class EvalBenchScoringTest < Minitest::Test
  include EvalBenchFixture

  def test_the_budget_never_allows_more_than_is_left
    budget = Giraffe::Eval::Budget.new(3)
    task = Giraffe::Eval::Suite.new(suite_data).tasks.first
    assert_equal [2.0, 0.5, nil], [0, 2.5, 0.5].map { |spent| budget.charge(spent) && budget.allowance(task) }
  end

  def test_equal_passes_are_decided_by_spend_then_time
    assert_equal ["b", "same passes, less spend"], winner(a: {settled_usd: 2.0}, b: {settled_usd: 1.0})
    assert_equal ["a", "same passes and spend, shorter median wall time"], winner(a: {wall_seconds: 1.0}, b: {wall_seconds: 2.0})
    assert_equal "a", winner(a: {passed: true, settled_usd: 9.0}, b: {settled_usd: 0.1}).first
  end

  def test_held_reservations_count_as_spend
    summary = Giraffe::Eval::SideSummary.new([row("a", settled_usd: 0.25, reserved_usd: 0.5)]).to_h
    assert_equal [0.25, 0.5, 0.75], summary.values_at("settled_usd", "reserved_usd", "cost_usd")
  end

  private

  def row(side, **fields) = Giraffe::Eval::Row.build(task_id: "greet", side: side, arm: side, status: "verified", **fields)

  def winner(a:, b:)
    Giraffe::Eval::Comparison.new([row("a", **a), row("b", **b)]).to_h.values_at("winner", "reason")
  end
end
