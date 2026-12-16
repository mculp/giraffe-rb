# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "rbconfig"
require_relative "../lib/giraffe/harness"

# What Model asks of a runner: these go through Model and a real runner, so they hold whatever the runner's own interface is.
class ModelRunnerTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  REVIEW = {"questions" => [], "summary" => "Looks fine", "findings" => []}.freeze
  DONE = {"questions" => [], "summary" => "Done"}.freeze

  # A checkout that never moves, so a call is judged only by what it was asked and what came back.
  class StillGit
    def head(_cwd) = "0123abc"
    def fingerprint(_cwd) = {"head" => "0123abc"}
    def unchanged!(_cwd, before:) = nil
  end

  class FakeCommand
    attr_reader :requests
    def initialize(output) = (@output, @requests = output, [])
    def run!(*, **) = "2.1.312 (Claude Code)"
    def capture(argv, **options)
      @requests << [argv, options]
      {"status" => 0, "stdout" => JSON.generate("type" => "result", "subtype" => "success", "is_error" => false, "total_cost_usd" => 0.5, "num_turns" => 3,
                                                "structured_output" => {"output" => @output}), "stderr" => ""}
    end
  end

  def setup = @tmp = Dir.mktmpdir("giraffe-model-runner-test-")
  def teardown = FileUtils.remove_entry(@tmp)

  def start(**overrides)
    Giraffe::Run.start(Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => @tmp, "runs_dir" => File.join(@tmp, "runs"), "context" => "+test/runs", "github_repo" => "example/app",
      "checks" => [[RbConfig.ruby, "-e", "1"]], "spec_command" => [RbConfig.ruby, "{spec}"], "runner" => "scripted").merge(overrides.transform_keys(&:to_s))),
                       ticket: {"id" => "DEMO-1", "title" => "Show a greeting", "description" => "Say hello."})
  end

  def asked(role, unit: "main", writable: false, inputs: {"files" => ["app.rb"]})
    Giraffe::Model::Request.new(role: role, attempt: "attempt-1", unit: unit, inputs: inputs, cwd: @tmp, writable: writable)
  end

  def role_schema(role) = JSON.parse(File.read(File.join(ROOT, "schemas", "#{role}.json")))
  def prompt_for(role, inputs) = File.read(File.join(ROOT, "prompts", "#{role}.md")) + "\n\n" + JSON.generate("preferences_and_skills" => [], "inputs" => inputs, "human_answers" => {})

  def test_a_request_becomes_what_a_runner_is_asked_in_these_fields_and_this_order
    request = asked("review", writable: false).for_runner(prompt: "the prompt", budget: 1.5).to_h
    assert_equal({step: "review", prompt: "the prompt", schema: role_schema("review"), cwd: @tmp, writable: false, budget_usd: 1.5,
                  profile: Giraffe::Runners::ToolProfile::NONE}, request)
    assert_equal %i[step prompt schema cwd writable budget_usd profile], request.keys
    assert_equal true, asked("build", writable: true).for_runner(prompt: "p", budget: 2).to_h[:writable]
  end

  def test_a_runner_is_asked_for_the_roles_prompt_schema_and_directory
    runner = Giraffe::Runners::Scripted.new({"review" => [REVIEW]})
    Giraffe::Model.new(start, runner: runner, git: StillGit.new).call(asked("review"))
    assert_equal [{step: "review", prompt: prompt_for("review", {"files" => ["app.rb"]}), schema: role_schema("review"), cwd: @tmp, writable: false, budget_usd: 3.0}], runner.calls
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

  def test_claude_is_asked_in_the_roles_schema_and_limit_with_the_prompt_on_stdin
    command = FakeCommand.new(DONE)
    run = start(call_budget_usd: 1.5)
    output = Giraffe::Model.new(run, runner: Giraffe::Runners::Claude.new(run.config, command: command), git: StillGit.new).call(asked("build", writable: true))
    assert_equal DONE, output
    argv, options = command.requests.last
    assert_equal "claude", argv.first
    assert_equal({"type" => "object", "properties" => {"output" => role_schema("build")}, "required" => ["output"], "additionalProperties" => false}, JSON.parse(argv[argv.index("--json-schema") + 1]))
    assert_equal "Read,Grep,Glob,Edit,Write", argv[argv.index("--tools") + 1]
    assert_equal "1.5", argv[argv.index("--max-budget-usd") + 1]
    assert_equal "sonnet", argv[argv.index("--model") + 1]
    assert_equal({cwd: @tmp, input: prompt_for("build", {"files" => ["app.rb"]}), timeout: 900}, options.slice(:cwd, :input, :timeout))
  end

  def test_claude_is_asked_to_only_read_when_the_request_is_not_writable
    command = FakeCommand.new(REVIEW)
    run = start
    Giraffe::Model.new(run, runner: Giraffe::Runners::Claude.new(run.config, command: command), git: StillGit.new).call(asked("review"))
    argv = command.requests.last.first
    assert_equal "Read,Grep,Glob", argv[argv.index("--tools") + 1]
    refute_includes argv, "Edit(/**)"
  end

  def test_the_model_a_role_runs_on_is_the_one_the_config_names_for_it
    command = FakeCommand.new(REVIEW)
    run = start(models: {"review" => "opus"})
    Giraffe::Model.new(run, runner: Giraffe::Runners::Claude.new(run.config, command: command), git: StillGit.new).call(asked("review"))
    argv = command.requests.last.first
    assert_equal "opus", argv[argv.index("--model") + 1]
  end

  def test_a_refused_output_retries_once_with_the_refusal_reason_and_respects_budget_and_cancellation
    fixed = REVIEW.merge("summary" => "Fixed")
    runner = Giraffe::Runners::Scripted.new({"review" => [{"output" => REVIEW, "cost_usd" => 0.4}, {"output" => fixed, "cost_usd" => 0.6}]})
    run = start
    calls = 0
    result = Giraffe::Model.new(run, runner: runner, git: StillGit.new).call(asked("review")) do |output|
      calls += 1
      raise Giraffe::InvalidOutput, "need concrete ref" if calls == 1
      output
    end
    assert_equal fixed, result
    assert_equal 2, runner.calls.length
    assert_equal "need concrete ref", JSON.parse(runner.calls.last[:prompt].lines.last)["previous_output_refused_because"]
    assert_in_delta 1.0, Giraffe::CallLedger.new(run).spent, 0.0001

    exhausted_runner = Giraffe::Runners::Scripted.new({"review" => [{"output" => REVIEW, "cost_usd" => 0.5}, fixed]})
    exhausted_model = Giraffe::Model.new(start(run_budget_usd: 0.5), runner: exhausted_runner, git: StillGit.new)
    error = assert_raises(Giraffe::Error) { exhausted_model.call(asked("review")) { raise Giraffe::InvalidOutput, "bad output" } }
    assert_match(/budget exhausted/, error.message)
    assert_equal 1, exhausted_runner.calls.length

    cancelled_run = start
    cancelled_runner = Giraffe::Runners::Scripted.new({"review" => [{"output" => REVIEW, "cost_usd" => 0.2}, fixed]})
    cancelled_model = Giraffe::Model.new(cancelled_run, runner: cancelled_runner, git: StillGit.new)
    assert_raises(Giraffe::Cancelled) do
      cancelled_model.call(asked("review")) do
        cancelled_run.cancel
        raise Giraffe::InvalidOutput, "bad output"
      end
    end
    assert_equal 1, cancelled_runner.calls.length
  end
end
