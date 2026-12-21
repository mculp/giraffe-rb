# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "../lib/giraffe/harness"
require_relative "../lib/giraffe/run_summary"
require_relative "support/core_claude_fixture"
require_relative "support/core_model_runner_fixture"

class ModelLedgerTest < Minitest::Test
  include CoreModelRunnerFixture

  OPUS = "claude-opus-5-6-20261201"
  SONNET = "claude-sonnet-5-6"

  def test_pinned_model_effort_and_actual_ids_survive_reloading
    run = start(models: {"review" => "opus[high]"})
    model(run, rows: {OPUS => {"inputTokens" => 1, "outputTokens" => 1}}).call(asked("review"))
    reloaded = Giraffe::Run.load(run.path)
    assert_dispatch(reloaded)
    assert_summary(reloaded)
  end

  def test_step_effort_overrides_the_pinned_level_without_losing_the_sandbox
    run = start(model: "sonnet[low]")
    writer = model(run, rows: {SONNET => {"costUSD" => 0.125}}, output: DONE)
    writer.begin_attempt("attempt-1", options: {"effort" => "max"})
    writer.call(asked("build", writable: true))
    assert_sandboxed_max(run)
  end

  def test_price_of_first_call_reduces_second_reservation_and_cli_limit
    run = start(run_budget_usd: 1.0, call_budget_usd: 0.9)
    reviewer = model(run, rows: {SONNET => {"outputTokens" => 75_000}})
    reviewer.call(asked("review", unit: "first"))
    reviewer.call(asked("review", unit: "second"))
    assert_equal ["0.9", "0.25"], command.requests.map { |argv, _| argv[argv.index("--max-budget-usd") + 1] }
  end

  def test_failed_mixed_call_is_charged_once_and_retains_both_ids
    run = start(model: "opus[medium]")
    reviewer = model(run, rows: {SONNET => {"costUSD" => 0.05}, OPUS => {"outputTokens" => 5000}}, subtype: "error_max_turns")
    assert_raises(Giraffe::MaxTurns) { reviewer.call(asked("review")) }
    assert_equal "failed", charge(run)["state"]
    assert_equal [1, 0.15, 0.0, [OPUS, SONNET]], breakdown(run).values_at("calls", "charged_usd", "reserved_usd", "model_ids")
  end

  def test_unpriced_usage_keeps_its_full_reservation_and_evidence
    run = start(model: "sonnet[high]", run_budget_usd: 1.0)
    reviewer = model(run, rows: {SONNET => {"costUSD" => 0.05}, "custom" => {"inputTokens" => 500}})
    assert_raises(Giraffe::InvalidOutput) { reviewer.call(asked("review")) }
    assert_unsettled(run)
    assert_match(/budget exhausted/, assert_raises(Giraffe::Error) { reviewer.call(asked("review", unit: "later")) }.message)
  end

  def test_rejects_bad_model_before_reserving
    run = start(model: "sonnet[loud]")
    reviewer = model(run, rows: {})
    assert_raises(Giraffe::Error) { reviewer.call(asked("review")) }
    assert_equal 0, reviewer.paid_calls
    assert_empty Giraffe::CallLedger.new(run).entries
  end

  def test_a_call_that_never_returns_a_bill_keeps_its_model_effort_and_budget
    run = start(model: "opus[high]", call_budget_usd: 1.0)
    runner = Giraffe::Runners::Claude.new(run.config, command: CoreClaudeFixture::FakeCommand.new("invalid json"))
    assert_raises(Giraffe::InvalidOutput) { Giraffe::Model.new(run, runner: runner, git: StillGit.new).call(asked("review")) }
    assert_equal ["opus", "high", 1.0], breakdown(run).values_at("model", "effort", "reserved_usd")
  end

  private

  attr_reader :command

  def model(run, rows:, output: REVIEW, subtype: "success")
    doc = {"type" => "result", "subtype" => subtype, "structured_output" => {"output" => output}, "modelUsage" => rows}
    @command = CoreClaudeFixture::FakeCommand.new(doc)
    runner = Giraffe::Runners::Claude.new(run.config, command: command)
    Giraffe::Model.new(run, runner: runner, git: StillGit.new)
  end

  def assert_dispatch(run)
    assert_equal ["--model", "opus", "--effort", "high"], command.requests.last.first.last(4)
    assert_equal "opus", charge(run)["model"]
    assert_in_delta 0.000024, charge(run).dig("usage", "models", OPUS, "cost_usd"), 1e-10
    assert_equal "high", charge(run)["effort"]
  end

  def assert_summary(run)
    assert_equal [1, 0.000024, 0.0], stats(run).values_at("calls", "charged_usd", "reserved_usd")
    assert_equal ["opus", "high", [OPUS], 1, 0.000024], breakdown(run).values_at("model", "effort", "model_ids", "calls", "charged_usd")
  end

  def assert_sandboxed_max(run)
    line = command.requests.first.first
    assert JSON.parse(line[line.index("--settings") + 1]).dig("sandbox", "enabled")
    assert_equal ["--model", "sonnet", "--effort", "max"], line.last(4)
    assert_equal "max", breakdown(run)["effort"]
  end

  def assert_unsettled(run)
    assert_equal 1.0, Giraffe::CallLedger.new(run).spent
    assert_equal 500, charge(run).dig("usage", "input_tokens")
    assert_equal [0.0, 1.0, "high", [SONNET, "custom"]], breakdown(run).values_at("charged_usd", "reserved_usd", "effort", "model_ids")
  end

  def charge(run) = Giraffe::CallLedger.new(run).entries.values.find { |row| row.key?("charge") }
  def stats(run) = Giraffe::RunSummary.for(run).fetch("stats")
  def breakdown(run) = stats(run).fetch("usage_by_model").first
end
