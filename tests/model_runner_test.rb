# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "rbconfig"
require_relative "../lib/giraffe/harness"
require_relative "../lib/giraffe/graph_view"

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
    writes = files.fetch("allowWrite")
    ["~/.bundle", "~/.gem", Gem.dir, File.realpath(Gem.bindir)].each { |path| assert_includes writes, path }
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
    assert_equal "opus", command.requests.last.first.then { |argv| argv[argv.index("--model") + 1] }
    assert_equal ["opus"], Giraffe::CallLedger.new(run).entries.values.filter_map { |entry| entry["model"] if entry.key?("charge") }, "the call's entry names the model it ran on"
  end
end

class BuildSandboxConfigTest < Minitest::Test
  include CoreModelRunnerFixture

  def test_strict_build_sandbox_limits_writes_to_shell_writes_and_gem_dir
    argv = build_argv(build_sandbox: "strict")
    sandbox = JSON.parse(argv[argv.index("--settings") + 1]).fetch("sandbox")
    cache = File.join(File.realpath(Dir.tmpdir), "giraffe-cache")
    assert_equal ["~/.bundle", "~/.gem", Gem.dir, cache], sandbox.dig("filesystem", "allowWrite")
  end

  def test_off_build_sandbox_enables_bash_without_settings_and_keeps_git_cred_suppression
    command = run_build(build_sandbox: "off")
    argv, options = command.requests.last
    assert_equal "Read,Grep,Glob,Edit,Write,Bash", argv[argv.index("--tools") + 1]
    refute_includes argv, "--settings"
    assert_equal ["1", ""], options[:env].values_at("CLAUDE_CODE_SUBPROCESS_ENV_SCRUB", "GIT_CONFIG_VALUE_0")
  end

  def test_shell_domains_accepts_wildcards_and_star_opt_in
    argv = build_argv(shell_domains: ["gems.example.com", "*.rubygems.org", "*.github.com", "*"])
    sandbox = JSON.parse(argv[argv.index("--settings") + 1]).fetch("sandbox")
    assert_equal ["gems.example.com", "*.rubygems.org", "*.github.com", "*"], sandbox.dig("network", "allowedDomains")
  end

  def test_invalid_shell_settings_are_refused_with_clear_messages
    assert_match(/build_sandbox must be strict, standard, or off/, assert_raises(Giraffe::Error) { start(build_sandbox: "loose") }.message)
    assert_match(/shell_domains entries must be hostnames/, assert_raises(Giraffe::Error) { start(shell_domains: ["https://gems.example.com"]) }.message)
    assert_match(/shell_writes must be an array/, assert_raises(Giraffe::Error) { start(shell_writes: "~/.gem") }.message)
  end

  private

  def build_argv(**overrides) = run_build(**overrides).requests.last.first

  def run_build(**overrides)
    command = FakeCommand.new(DONE)
    run = start(**overrides)
    Giraffe::Model.new(run, runner: Giraffe::Runners::Claude.new(run.config, command: command), git: StillGit.new).call(asked("build", writable: true))
    command
  end
end

class ClaudeShellToolchainTest < Minitest::Test
  def setup
    @root = File.realpath(Dir.mktmpdir("giraffe-toolchain-"))
    @fake_home, @worktree = File.join(root, "home"), File.join(root, "app")
    FileUtils.mkdir_p([fake_home, worktree])
  end

  def teardown = FileUtils.remove_entry(root)

  def test_detects_separate_gem_home_bundle_path_and_target_ruby_version
    paths = create_multi_ruby_layout
    env = {"GEM_HOME" => paths[:gem_home], "BUNDLE_PATH" => paths[:bundle_path], "RBENV_ROOT" => paths[:rbenv]}
    profile = shell_profile(env: env)
    assert_multi_ruby_allowed(profile.sandbox.fetch("filesystem"), paths: paths)
  end

  def test_detects_node_caches_and_runtimes_for_node_repos
    nvm_nodes = File.join(fake_home, ".nvm", "versions", "node")
    FileUtils.mkdir_p(nvm_nodes)
    File.write(File.join(worktree, "package.json"), "{}\n")
    files = shell_profile(env: {"NVM_DIR" => File.join(fake_home, ".nvm")}).sandbox.fetch("filesystem")
    assert_equal [true, true], [files.fetch("allowWrite").include?(File.join(fake_home, ".npm")), files.fetch("allowRead").include?(nvm_nodes)]
  end

  def test_never_opens_home_credentials_or_credential_ancestors_from_env
    FileUtils.mkdir_p([File.join(fake_home, ".ssh"), File.join(fake_home, ".local", "share", "temper")])
    env = {"GEM_HOME" => fake_home, "BUNDLE_PATH" => File.join(fake_home, ".ssh"), "GEM_PATH" => File.join(fake_home, ".local", "share")}
    files = shell_profile(env: env).sandbox.fetch("filesystem")
    forbidden = [fake_home, File.join(fake_home, ".ssh"), File.join(fake_home, ".local", "share"), File.join(fake_home, ".local", "share", "temper")]
    assert_empty (files.fetch("allowWrite") + files.fetch("allowRead")) & forbidden
  end

  private

  attr_reader :root, :fake_home, :worktree

  def shell_profile(env:)
    config = Giraffe::Config::DEFAULTS.merge("build_sandbox" => "standard")
    Giraffe::Sandbox::ClaudeShell.new(config, env: env, home: fake_home).profile(worktree)
  end

  def create_multi_ruby_layout
    rbenv = File.join(fake_home, ".rbenv")
    target = File.join(rbenv, "versions", "3.3.6")
    other = File.join(rbenv, "versions", "3.2.0")
    FileUtils.mkdir_p([File.join(target, "lib", "ruby", "gems"), File.join(target, "bin"), File.join(other, "lib", "ruby", "gems"), File.join(rbenv, "shims"), File.join(worktree, ".bundle")])
    write_ruby_project_files(rbenv: rbenv, target: target, other: other)
  end

  def write_ruby_project_files(rbenv:, target:, other:)
    File.write(File.join(worktree, ".ruby-version"), "3.3.6\n")
    File.write(File.join(worktree, ".bundle", "config"), "---\nBUNDLE_PATH: \"vendor/bundle\"\n")
    {rbenv: rbenv, target: target, other: other, gem_home: File.join(root, "other-ruby-gems"), bundle_path: File.join(root, "bundle-dir")}
  end

  def assert_multi_ruby_allowed(files, paths:)
    writes = files.fetch("allowWrite")
    [paths[:gem_home], paths[:bundle_path], File.join(worktree, "vendor", "bundle"), File.join(paths[:target], "lib", "ruby", "gems"),
     File.join(paths[:target], "bin"), File.join(paths[:rbenv], "shims")].each { |path| assert_includes writes, path }
    refute_includes writes, File.join(paths[:other], "lib", "ruby", "gems")
    assert_includes files.fetch("allowRead"), paths[:target]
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

# A call the operator cancels in flight was interrupted: it is not a failure, and its reservation stays charged.
class ModelCancelledCallTest < Minitest::Test
  include CoreModelRunnerFixture

  def test_a_call_cancelled_in_flight_is_interrupted_and_keeps_its_reservation
    run = start
    cancel_in_flight(run, attempt: run.coordinator.start("TRIAGE").fetch("attempt_id"))
    triage = Giraffe::GraphView.new(run).snapshot["nodes"].find { |node| node["id"] == "TRIAGE" }["attempts"].last
    assert_equal [false, [], [{"model" => nil, "state" => "interrupted"}]], triage.values_at("active", "active_models", "model_history")
    assert_equal [[3.0, "started"]], Giraffe::CallLedger.new(run).entries.values.map { |entry| entry.values_at("charge", "state") }
  end

  private def cancel_in_flight(run, attempt:)
    runner = Giraffe::Runners::Scripted.new({"triage" => [->(_) { run.cancel.then { raise Giraffe::Cancelled, "run cancelled" } }]})
    model = Giraffe::Model.new(run, runner: runner, git: StillGit.new)
    assert_raises(Giraffe::Cancelled) { model.call(asked("triage").with(attempt: attempt)) }
  end
end
