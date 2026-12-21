# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/cli_options"
require_relative "../lib/giraffe/harness"
require_relative "support/core_model_runner_fixture"
require_relative "support/harness_fixture"

class RunGuardUnitTest < Minitest::Test
  include CoreModelRunnerFixture

  def test_zero_cost_calls_trip_max_model_calls_even_when_spent_stays_zero
    run = start(max_model_calls: 2, run_budget_usd: 100.0)
    runner = Giraffe::Runners::Scripted.new({"review" => Array.new(3) { {"output" => REVIEW, "cost_usd" => 0.0} }})
    model = Giraffe::Model.new(run, runner: runner, git: StillGit.new)
    2.times { |i| model.call(asked("review", unit: "u#{i}")) }
    assert_zero_cost_limit_tripped(run: run, model: model)
  end

  def test_max_run_seconds_persists_across_resumes_and_trips_cleanly
    run = start(max_run_seconds: 10)
    ticks = [100.0, 106.0]
    Giraffe::RunGuard.new(run, clock: -> { ticks.size > 1 ? ticks.shift : ticks.first }).record_elapsed!
    assert_elapsed_trips_on_resume(run: run)
  end

  def test_max_loop_ticks_stops_zero_progress_advance_spin
    guard = Giraffe::RunGuard.new(start, clock: -> { 0.0 })
    projection = {"open_attempts" => [], "runnable" => ["TRIAGE"]}
    Giraffe::RunGuard::MAX_LOOP_TICKS.times { guard.check_advance!(projection: projection) }
    error = assert_raises(Giraffe::RunLimitExceeded) { guard.check_advance!(projection: projection) }
    assert_match(/max_loop_ticks limit \(201\/200\)/, error.message)
  end

  def test_run_limits_config_validation_refuses_invalid_values
    assert_match(/max_run_seconds must be positive/, assert_raises(Giraffe::Error) { start(max_run_seconds: 0) }.message)
    assert_match(/max_model_calls must be a positive integer/, assert_raises(Giraffe::Error) { start(max_model_calls: 1.5) }.message)
    assert_match(/max_build_attempts must be a positive integer/, assert_raises(Giraffe::Error) { start(max_build_attempts: -1) }.message)
  end

  def test_failure_identity_normalizes_timestamps_and_pids
    klass = Giraffe::Steps::Verify::FailureIdentity
    first = klass.for("reason" => "Executable verification failed", "checks" => [{"command" => ["rspec"], "exit_code" => 1, "excerpt" => "2026-12-16T10:01:02Z pid=101 failed"}])
    second = klass.for("reason" => "Executable verification failed", "checks" => [{"command" => ["rspec"], "exit_code" => 1, "excerpt" => "2026-12-17T14:55:09.123Z pid=9876 failed"}])
    assert_equal first, second
  end

  def test_resume_recovery_validates_max_build_attempts_flag
    parsed = Giraffe::CliOptions.new(["resume", "--max-build-attempts", "6", "run.jsonl"]).parse
    assert_equal 6, parsed.options[:max_build_attempts]
    assert_match(/requires resume/, assert_raises(Giraffe::Error) { Giraffe::CliOptions.new(["status", "--max-build-attempts", "6", "r"]).parse }.message)
    assert_match(/positive integer/, assert_raises(Giraffe::Error) { Giraffe::CliOptions.new(["resume", "--max-build-attempts", "0", "r"]).parse }.message)
    assert_match(/cannot exceed/, assert_raises(Giraffe::Error) { Giraffe::CliOptions.new(["resume", "--max-build-attempts", "21", "r"]).parse }.message)
  end

  def test_resume_with_raised_max_model_calls_unblocks_and_persists
    run = paused_at_two_calls
    resume_with(run, max_model_calls: 5)
    assert_nil Giraffe::RunGuard.new(Giraffe::Run.load(run.path)).check_call!(role: "review")
    resume_with(run, max_model_calls: 3)
    assert_equal [5, 2], [runtime_cap(run), Giraffe::Run.load(run.path).config["max_model_calls"]]
  end

  def test_max_model_calls_flag_never_lowers_configured_or_default_cap
    configured = start(max_model_calls: 90)
    resume_with(configured, max_model_calls: 10)
    defaulted = start
    resume_with(defaulted, max_model_calls: 10)
    assert_equal [90, 60], [runtime_cap(configured), runtime_cap(defaulted)]
  end

  def test_resume_without_max_model_calls_writes_no_runtime_key
    run = start
    Giraffe::ResumeRecovery.new(Giraffe::Run.load(run.path), options: {max_build_attempts: 6}).call
    refute Giraffe::Run.load(run.path).state.fetch("runtime", {}).key?("max_model_calls")
  end

  def test_help_lists_max_model_calls_flag
    assert_includes Giraffe::CliHelp::USAGE, "[--max-model-calls N]"
    assert_match(/--max-model-calls N raises.*1\.\.500.*never lowers/, Giraffe::CliHelp::USAGE)
  end

  def test_resume_with_raised_max_run_seconds_unblocks_and_never_lowers
    run = start(max_run_seconds: 10).tap { |item| item.checkpoint("elapsed_seconds", value: 15.0) }
    assert_equal 3600, Giraffe::CliOptions.new(["resume", "--max-run-seconds", "3600", "run.jsonl"]).parse.options[:max_run_seconds]
    resume_with(run, max_run_seconds: 30)
    assert_nil Giraffe::RunGuard.new(Giraffe::Run.load(run.path), clock: -> { 0.0 }).check_call!(role: "build")
    assert_equal 30, resume_with(run, max_run_seconds: 5).then { Giraffe::Run.load(run.path).state.dig("runtime", "max_run_seconds") }
  end

  private

  def resume_with(run, **options)
    Giraffe::ResumeRecovery.new(Giraffe::Run.load(run.path), options: options).call
  end

  def runtime_cap(run) = Giraffe::Run.load(run.path).state.dig("runtime", "max_model_calls")

  def paused_at_two_calls
    run = start(max_model_calls: 2)
    model = Giraffe::Model.new(run, runner: Giraffe::Runners::Scripted.new({"review" => Array.new(3) { {"output" => REVIEW, "cost_usd" => 0.0} }}), git: StillGit.new)
    3.times { |i| model.call(asked("review", unit: "u#{i}")) } rescue nil
    run
  end

  def assert_zero_cost_limit_tripped(run:, model:)
    assert_in_delta 0.0, Giraffe::CallLedger.new(run).spent, 0.0001
    error = assert_raises(Giraffe::RunLimitExceeded) { model.call(asked("review", unit: "u2")) }
    assert_match(/reached max_model_calls limit \(2\/2\)/, error.message)
    assert_includes error.message, "bin/giraffe resume --max-model-calls N <run.jsonl>"
  end

  def assert_elapsed_trips_on_resume(run:)
    reloaded = Giraffe::Run.load(run.path)
    assert_in_delta 6.0, reloaded.state.dig("runtime", "elapsed_seconds"), 0.01
    ticks = [200.0, 205.0]
    error = assert_raises(Giraffe::RunLimitExceeded) { Giraffe::RunGuard.new(reloaded, clock: -> { ticks.size > 1 ? ticks.shift : ticks.first }).check_call!(role: "build") }
    assert_match(/reached max_run_seconds limit/, error.message)
  end
end

class RunGuardHarnessTest < Minitest::Test
  include HarnessFixture

  def test_oscillating_distinct_failures_trip_max_build_attempts_and_pause_cleanly
    run = start(max_build_attempts: 2)
    error = assert_raises(Giraffe::RunLimitExceeded) { execute(run, data: oscillating_script) }
    assert_match(/run stopped at BUILD: reached max_build_attempts limit \(2\/2\)/, error.message)
    assert_paused_in_ledger(run)
    assert_raised_build_attempts_unblocks(run)
  end

  def test_harness_pauses_cleanly_when_wall_clock_limit_trips
    run = start(max_run_seconds: 5)
    ticks = [0.0, 6.0]
    guard = Giraffe::RunGuard.new(run, clock: -> { ticks.size > 1 ? ticks.shift : ticks.first })
    error = assert_raises(Giraffe::RunLimitExceeded) { run_with_guard(run, guard: guard) }
    assert_equal ["paused", error.message], Giraffe::Run.load(run.path).state.values_at("status", "error")
  end

  private

  def oscillating_script
    data = distinct_edits_script(4)
    data["audit"] = [unmet_clause(0), unmet_clause(1), unmet_clause(0), unmet_clause(1)]
    data
  end

  def unmet_clause(index)
    audit = copy(script["audit"][0])
    id = audit["clauses"][index]["clause_id"]
    audit["clauses"][index] = {"clause_id" => id, "verdict" => "unmet", "reason" => "Clause #{index} failed"}
    audit
  end

  def assert_paused_in_ledger(run)
    reloaded = Giraffe::Run.load(run.path)
    assert_equal "paused", reloaded.state["status"]
    assert_match(/max_build_attempts limit \(2\/2\)/, reloaded.state["error"])
    assert_equal 2, reloaded.events.count { |event| event["e"] == "node" && event["node"] == "BUILD" && event["phase"] == "start" }
  end

  def assert_raised_build_attempts_unblocks(run)
    reloaded = Giraffe::Run.load(run.path)
    Giraffe::ResumeRecovery.new(reloaded, options: {max_build_attempts: 5}).call
    raised = Giraffe::Run.load(run.path)
    assert_equal 5, raised.state.dig("runtime", "max_build_attempts")
    assert_nil Giraffe::RunGuard.new(raised).check_advance!(projection: {"open_attempts" => [], "runnable" => ["BUILD"]})
  end

  def run_with_guard(run, guard:)
    Giraffe::Harness.new(run, runner: Giraffe::Runners::Scripted.new(script), github: github, run_guard: guard).run
  end
end
