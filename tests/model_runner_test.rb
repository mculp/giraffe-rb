# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "rbconfig"
require_relative "../lib/giraffe/harness"

# What Model asks of a runner: these go through Model and a real runner, so they hold whatever the runner's own interface is.
require_relative "support/core_model_runner_fixture"

class ModelRunnerTest < Minitest::Test
  include CoreModelRunnerFixture

  def test_a_request_becomes_what_a_runner_is_asked_in_these_fields_and_this_order
    request = asked("review", writable: false).for_runner(prompt: "the prompt", budget: 1.5).to_h
    assert_equal({step: "review", prompt: "the prompt", schema: role_schema("review"), cwd: tmp, writable: false, budget_usd: 1.5,
                  profile: Giraffe::Runners::ToolProfile::NONE}, request)
    assert_equal %i[step prompt schema cwd writable budget_usd profile], request.keys
    assert_equal true, asked("build", writable: true).for_runner(prompt: "p", budget: 2).to_h[:writable]
  end

  def test_a_runner_is_asked_for_the_roles_prompt_schema_and_directory
    runner = Giraffe::Runners::Scripted.new({"review" => [REVIEW]})
    Giraffe::Model.new(start, runner: runner, git: StillGit.new).call(asked("review"))
    assert_equal [{step: "review", prompt: prompt_for("review", inputs: {"files" => ["app.rb"]}), schema: role_schema("review"), cwd: tmp, writable: false, budget_usd: 3.0}], runner.calls
  end

  def test_a_writer_is_asked_to_write
    runner = Giraffe::Runners::Scripted.new({"build" => [DONE]})
    Giraffe::Model.new(start, runner: runner, git: StillGit.new).call(asked("build", writable: true))
    assert_equal [true], runner.calls.map { |call| call[:writable] }
  end

  def test_a_runner_is_limited_to_the_smaller_of_the_call_budget_and_what_the_run_has_left
    runner = Giraffe::Runners::Scripted.new({"review" => [{"output" => REVIEW, "cost_usd" => 2.75}, REVIEW]})
    model = Giraffe::Model.new(start(call_budget_usd: 3.0, run_budget_usd: 4.0), runner: runner, git: StillGit.new)
    model.call(asked("review", unit: "first"))
    model.call(asked("review", unit: "second"))
    assert_equal [3.0, 1.25], runner.calls.map { |call| call[:budget_usd] }
  end
end

class ModelClaudeRunnerTest < Minitest::Test
  include CoreModelRunnerFixture

  def test_claude_is_asked_in_the_roles_schema_and_limit_with_the_prompt_on_stdin
    command = run_claude_build
    argv, options = command.requests.last
    assert_claude_build_flags(argv: argv)
    assert_equal({cwd: tmp, input: prompt_for("build", inputs: {"files" => ["app.rb"]}), timeout: 900}, options.slice(:cwd, :input, :timeout))
  end

  private def run_claude_build
    command = FakeCommand.new(DONE)
    run = start(call_budget_usd: 1.5)
    output = Giraffe::Model.new(run, runner: Giraffe::Runners::Claude.new(run.config, command: command), git: StillGit.new).call(asked("build", writable: true))
    assert_equal DONE, output
    command
  end

  private def assert_claude_build_flags(argv:)
    assert_equal "claude", argv.first
    assert_equal({"type" => "object", "properties" => {"output" => role_schema("build")}, "required" => ["output"], "additionalProperties" => false}, JSON.parse(argv[argv.index("--json-schema") + 1]))
    assert_equal "Read,Grep,Glob,Edit,Write,Bash", argv[argv.index("--tools") + 1]
    assert_build_sandbox(argv: argv)
    assert_equal ["1.5", "sonnet"], [argv[argv.index("--max-budget-usd") + 1], argv[argv.index("--model") + 1]]
  end

  # The shell runs any command, but only inside the sandbox the config describes.
  private def assert_build_sandbox(argv:)
    sandbox = JSON.parse(argv[argv.index("--settings") + 1]).fetch("sandbox")
    assert_equal [true, true, false], sandbox.values_at("enabled", "failIfUnavailable", "allowUnsandboxedCommands")
    assert_equal Giraffe::Config::DEFAULTS["shell_domains"], sandbox.dig("network", "allowedDomains")
    assert_build_files(sandbox.fetch("filesystem"))
  end

  private def assert_build_files(files)
    assert_equal ["~/.bundle", "~/.gem", Gem.dir], files.fetch("allowWrite")
    assert_equal ["~/", File.join(File.realpath(Dir.home), ".ssh")], files.fetch("denyRead").first(2)
    assert_includes files.fetch("allowRead"), File.realpath(tmp)
  end

  def test_claude_is_asked_to_only_read_when_the_request_is_not_writable
    argv = claude_read_only_argv
    assert_equal "Read,Grep,Glob", argv[argv.index("--tools") + 1]
    refute_includes argv, "Edit(/**)"
    refute_includes argv, "--settings"
  end

  private def claude_read_only_argv
    command = FakeCommand.new(REVIEW)
    run = start
    Giraffe::Model.new(run, runner: Giraffe::Runners::Claude.new(run.config, command: command), git: StillGit.new).call(asked("review"))
    argv = command.requests.last.first
    argv
  end

  def test_the_model_a_role_runs_on_is_the_one_the_config_names_for_it
    command = FakeCommand.new(REVIEW)
    run = start(models: {"review" => "opus"})
    Giraffe::Model.new(run, runner: Giraffe::Runners::Claude.new(run.config, command: command), git: StillGit.new).call(asked("review"))
    argv = command.requests.last.first
    assert_equal "opus", argv[argv.index("--model") + 1]
  end
end

class ModelRunnerRecoveryTest < Minitest::Test
  include CoreModelRunnerFixture

  def test_a_refused_output_retries_once_with_the_refusal_reason_and_respects_budget_and_cancellation
    fixed = REVIEW.merge("summary" => "Fixed")
    assert_successful_retry(fixed: fixed)
    assert_budget_prevents_retry(fixed: fixed)
    assert_cancelled_run_does_not_retry(fixed: fixed)
  end

  private def assert_successful_retry(fixed:)
    runner = Giraffe::Runners::Scripted.new({"review" => [{"output" => REVIEW, "cost_usd" => 0.4}, {"output" => fixed, "cost_usd" => 0.6}]})
    run = start
    assert_equal fixed, validate_with_one_refusal(run: run, runner: runner)
    assert_retry_evidence(runner, run: run)
  end

  private def assert_retry_evidence(runner, run:)
    assert_equal 2, runner.calls.length
    assert_equal "need concrete ref", JSON.parse(runner.calls.last[:prompt].lines.last)["previous_output_refused_because"]
    assert_in_delta 1.0, Giraffe::CallLedger.new(run).spent, 0.0001
  end

  private def validate_with_one_refusal(run:, runner:)
    calls = 0
    Giraffe::Model.new(run, runner: runner, git: StillGit.new).call(asked("review")) do |output|
      calls += 1
      accept_after_first_attempt(output, calls: calls)
    end
  end

  private def accept_after_first_attempt(output, calls:)
    raise Giraffe::InvalidOutput, "need concrete ref" if calls == 1
    output
  end

  private def assert_budget_prevents_retry(fixed:)
    exhausted_runner = Giraffe::Runners::Scripted.new({"review" => [{"output" => REVIEW, "cost_usd" => 0.5}, fixed]})
    exhausted_model = Giraffe::Model.new(start(run_budget_usd: 0.5), runner: exhausted_runner, git: StillGit.new)
    error = assert_raises(Giraffe::Error) { exhausted_model.call(asked("review")) { raise Giraffe::InvalidOutput, "bad output" } }
    assert_match(/budget exhausted/, error.message)
    assert_equal 1, exhausted_runner.calls.length
  end

  private def assert_cancelled_run_does_not_retry(fixed:)
    cancelled_run = start
    cancelled_runner = Giraffe::Runners::Scripted.new({"review" => [{"output" => REVIEW, "cost_usd" => 0.2}, fixed]})
    cancelled_model = Giraffe::Model.new(cancelled_run, runner: cancelled_runner, git: StillGit.new)
    assert_raises(Giraffe::Cancelled) { cancelled_model.call(asked("review")) { cancel_and_refuse(cancelled_run) } }
    assert_equal 1, cancelled_runner.calls.length
  end

  private def cancel_and_refuse(run)
    run.cancel
    raise Giraffe::InvalidOutput, "bad output"
  end
end
