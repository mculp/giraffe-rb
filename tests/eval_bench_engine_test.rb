# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "stringio"
require "tmpdir"
require_relative "support/eval_bench_fixture"

# Real runs of this checkout's engine, with scripted model answers.
class EvalBenchEngineTest < Minitest::Test
  include EvalBenchFixture

  def test_both_arms_run_the_engine_and_the_hidden_test_decides
    assert_equal 0, bench("--arm-a", scripted_arm("right", greeting: "fixed"), "--arm-b", scripted_arm("wrong", greeting: "nope"))
    assert_rows
    assert_equal ["a", "more tasks passed"], scorecard.fetch("comparison").values_at("winner", "reason")
    assert_kept
  end

  def test_a_run_that_stops_is_recorded_and_cleaned_up
    assert_equal 0, bench("--arm-a", scripted_arm("broken", greeting: "fixed", answers: {"triage" => []}), "--arm-b", "self-review", "--max-cost-usd", "0.06",
                          suite: write_json("suite.json", data: cheap_suite))
    assert_stopped(scorecard.fetch("rows").first)
  end

  private

  # One trial's worth of money, so the second arm is skipped and no real model can be called.
  def cheap_suite = suite_data.tap { |data| data["defaults"]["max_cost_usd"] = 0.06 }

  def assert_rows
    a, b = scorecard.fetch("rows")
    assert_equal [[true, "verified", 1], [false, "verified", 1]], [a, b].map { |row| row.values_at("passed", "status", "verify_attempts") }
    assert a["model_calls"].positive?
    assert_equal [true, false], [a, b].map { |row| row["verified_and_passed"] }
  end

  def assert_kept
    assert_includes File.read(File.join(out_dir, "trials", "greet-a", "candidate.patch")), "+puts 'fixed'"
    assert File.file?(File.join(out_dir, "trials", "greet-b", "run.jsonl"))
    %w[greet-a greet-b].each { |trial| assert_state_kept(File.join(out_dir, "trials", trial, "run.state.jsonl")) }
    assert_empty leftovers
  end

  # The kept journal replays to the run's last state, with every call and its answer.
  def assert_state_kept(path)
    state = Giraffe::LocalStore.read_states(path.sub(".state.jsonl", ".jsonl")).max_by { |row| row["revision"] }
    assert_equal "verified", state["status"]
    assert_includes state.dig("runtime", "calls").values.map { |entry| entry["role"] }, "review"
  end

  def assert_stopped(row)
    assert_equal [false, "paused"], row.values_at("passed", "status")
    assert_match(/script exhausted/, row["error"])
    assert_empty leftovers
  end
end
