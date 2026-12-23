# frozen_string_literal: true

require "fileutils"
require "json"
require "minitest/autorun"
require "tmpdir"
require_relative "../lib/giraffe/runners/claude"
require_relative "../lib/giraffe/runners/task"

# A profile opens exactly what it names, for a caller that asks for it, and nothing else on the deny list.
class ToolProfileTest < Minitest::Test
  Profile = Giraffe::Runners::ToolProfile
  REPLY = JSON.generate({"type" => "result", "subtype" => "success", "is_error" => false,
                          "structured_output" => {"output" => {}}, "total_cost_usd" => 0.1, "num_turns" => 1})
  class FakeCommand
    attr_reader :requests
    def initialize
      @requests = []
    end
    def run!(*, **) = "2.1.318 (Claude Code)"
    def capture(argv, **options)
      requests << [argv, options]
      {"status" => 0, "stdout" => REPLY, "stderr" => ""}
    end
  end

  def config = {"claude_bin" => "claude", "max_turns" => 10, "call_timeout" => 60, "model" => "opus"}
  def builder = Profile.new(bash: ["node tools/check.mjs", "git status", "git diff"], subagents: "sonnet", effort: "medium")
  def task(profile = Profile::NONE, writable: true) = Giraffe::Runners::Task.new(step: "build", prompt: "p", schema: {}, cwd: Dir.pwd, writable: writable, budget_usd: 2, profile: profile)
  def argv(profile = Profile::NONE, **) = Giraffe::Runners::ClaudeArgv.new(config: config, task: task(profile, **)).to_a
  def list_after(flag, line:) = line[(line.index(flag) + 1)..].take_while { |part| !part.start_with?("--") }
  def denied(line) = list_after("--disallowedTools", line: line)

  def test_no_profile_leaves_the_command_line_as_it_was
    assert_equal argv, Giraffe::Runners::ClaudeArgv.new(config: config, task: Giraffe::Runners::Task.new(step: "build", prompt: "p", schema: {}, cwd: Dir.pwd, writable: true, budget_usd: 2)).to_a
    assert_includes denied(argv), "Bash"
    refute_includes argv, "--effort"
  end

  def test_a_builder_runs_only_the_named_commands
    line = argv(builder)
    assert_equal "Read,Grep,Glob,Edit,Write,Bash,Agent", line[line.index("--tools") + 1]
    assert_builder_permissions(line: line)
    assert_equal "default", line[line.index("--permission-mode") + 1]
  end

  private def assert_builder_permissions(line:)
    allowed = list_after("--allowedTools", line: line)
    assert_equal ["Bash(node tools/check.mjs:*)", "Bash(git status:*)", "Bash(git diff:*)"], allowed.grep(/\ABash/)
    refute_includes allowed, "Bash"
  end

  def test_opening_the_shell_and_subagents_keeps_every_other_deny
    assert_equal Giraffe::Runners::ClaudeArgv::DENIED[1..] - %w[Bash Agent Task], denied(argv(builder))
    assert_includes denied(argv(builder)), "WebFetch"
    assert_includes denied(argv(builder)), "Edit(/**/.git/**)"
    assert_includes denied(argv(Profile.new(bash: ["git status"]))), "Agent"
  end

  def test_effort_travels_as_its_own_flag
    line = argv(builder)
    assert_equal "medium", line[line.index("--effort") + 1]
  end

  def test_commands_run_without_the_model_credential_and_subagents_on_the_named_model
    command = FakeCommand.new
    ENV["CLAUDE_CODE_OAUTH_TOKEN"] = "token"
    assert_subprocess_environment(command: command)
  ensure
    ENV.delete("CLAUDE_CODE_OAUTH_TOKEN")
  end

  private def assert_subprocess_environment(command:)
    Giraffe::Runners::Claude.new(config, command: command).call(task(builder))
    env = command.requests.last.last[:env]
    assert_equal "1", env["CLAUDE_CODE_SUBPROCESS_ENV_SCRUB"]
    assert_equal "sonnet", env["CLAUDE_CODE_SUBAGENT_MODEL"]
    assert_no_env_scrub_without_commands(command)
  end

  private def assert_no_env_scrub_without_commands(command)
    Giraffe::Runners::Claude.new(config, command: command).call(task)
    refute command.requests.last.last[:env].key?("CLAUDE_CODE_SUBPROCESS_ENV_SCRUB")
  end

  def test_a_sandboxed_shell_runs_any_command_under_its_settings
    profile = Profile.sandboxed(writes: ["~/.gem"], domains: ["rubygems.org"], hidden: ["~/.ssh"])
    line = argv(profile)
    assert_equal [true, false], [list_after("--allowedTools", line: line).include?("Bash"), denied(line).include?("Bash")]
    assert_equal({"sandbox" => profile.sandbox}, JSON.parse(line[line.index("--settings") + 1]))
    assert_raises(Giraffe::Error) { Profile.sandboxed(writes: [""], domains: [], hidden: []) }
  end

  # The shell gets what project code may inherit, and no credential the engine holds.
  def test_a_sandboxed_shell_inherits_no_secret
    secrets = {"GITHUB_TOKEN" => "g", "LINEAR_API_KEY" => "l", "TEMPER_TOKEN" => "t", "GEM_HOME" => "/gems"}
    env = with_env(secrets) { sandboxed_call_env }
    assert_equal ["/gems", "1", "credential.helper", ""], env.values_at("GEM_HOME", "CLAUDE_CODE_SUBPROCESS_ENV_SCRUB", "GIT_CONFIG_KEY_0", "GIT_CONFIG_VALUE_0")
    assert_empty env.keys & %w[GITHUB_TOKEN LINEAR_API_KEY TEMPER_TOKEN]
  end

  private def sandboxed_call_env
    command = FakeCommand.new
    Giraffe::Runners::Claude.new(config, command: command).call(task(Profile.sandboxed(writes: [], domains: [], hidden: [])))
    command.requests.last.last[:env]
  end

  private def with_env(values)
    saved = ENV.to_h.slice(*values.keys)
    ENV.update(values)
    yield
  ensure
    values.each_key { |key| saved.key?(key) ? ENV[key] = saved[key] : ENV.delete(key) }
  end

  def test_a_prefix_cannot_widen_into_a_shell
    ["git status; curl x", "git status && rm -rf /", "node $(cat x)", "cat `x`", "echo > f", "git *", "", "  ", "a\nb", "sh -c 'x'"].each do |prefix|
      assert_raises(Giraffe::Error, prefix.inspect) { Profile.new(bash: [prefix]) }
    end
    assert_raises(Giraffe::Error) { Profile.new(bash: [nil]) }
  end

  def test_only_known_efforts_and_plain_model_names
    assert_raises(Giraffe::Error) { Profile.new(effort: "extreme") }
    assert_raises(Giraffe::Error) { Profile.new(subagents: "sonnet --dangerously-skip-permissions") }
    assert_equal "claude-sonnet-5-5", Profile.new(subagents: "claude-sonnet-5-5").subagents
  end

  def test_a_profile_reads_from_json
    profile = Profile.from(JSON.parse('{"bash":["node tools/check.mjs"],"subagents":"sonnet","effort":"medium"}'))
    assert_equal ["Bash(node tools/check.mjs:*)"], profile.bash_rules
    assert_equal Profile::NONE, Profile.from({})
  end
end

# Under the scrub, claude 2.1.354 allows only its default mode. Asked for another it warns on every call, and the warning
# then hides why a call failed.
class ScrubbedPermissionModeTest < Minitest::Test
  Profile = Giraffe::Runners::ToolProfile

  def test_a_call_with_a_shell_asks_for_the_mode_claude_will_give_it
    shells = [Profile.new(bash: ["git status"]), Profile.sandboxed(writes: [], domains: [], hidden: []), Profile.unsandboxed]
    assert_equal %w[default default default], shells.map { |profile| mode(profile) }
    assert_equal "dontAsk", mode(Profile::NONE)
  end

  private

  def mode(profile)
    task = Giraffe::Runners::Task.new(step: "build", prompt: "p", schema: {}, cwd: Dir.pwd, writable: true, budget_usd: 2, profile: profile)
    line = Giraffe::Runners::ClaudeArgv.new(config: {"claude_bin" => "claude", "max_turns" => 10, "model" => "opus"}, task: task).to_a
    line[line.index("--permission-mode") + 1]
  end
end

class BuildShellProfileTest < Minitest::Test
  Profile = Giraffe::Runners::ToolProfile

  class StubCommand
    attr_reader :requests, :response

    def initialize(response)
      @response, @requests = response, []
    end

    def run!(*, **) = "2.1.318 (Claude Code)"

    def capture(argv, **options)
      requests << [argv, options]
      response
    end
  end

  def config = {"claude_bin" => "claude", "max_turns" => 10, "call_timeout" => 60, "model" => "opus"}
  def task(profile) = Giraffe::Runners::Task.new(step: "build", prompt: "p", schema: {}, cwd: Dir.pwd, writable: true, budget_usd: 2, profile: profile)
  def list_after(flag, line:) = line[(line.index(flag) + 1)..].take_while { |part| !part.start_with?("--") }

  def test_unsandboxed_profile_opens_bash_without_settings_and_keeps_other_denies
    line = Giraffe::Runners::ClaudeArgv.new(config: config, task: task(Profile.unsandboxed)).to_a
    assert_equal "Read,Grep,Glob,Edit,Write,Bash", line[line.index("--tools") + 1]
    assert_includes list_after("--allowedTools", line: line), "Bash"
    refute_includes line, "--settings"
    assert_equal Giraffe::Runners::ClaudeArgv::DENIED[1..] - ["Bash"], list_after("--disallowedTools", line: line)
  end

  def test_unsandboxed_shell_inherits_toolchain_env_and_still_blocks_credentials
    parent = {"GITHUB_TOKEN" => "g", "LINEAR_API_KEY" => "l", "RBENV_ROOT" => "/rbenv", "HTTPS_PROXY" => "http://proxy:8080"}
    env = with_env(parent) { capture_env(Profile.unsandboxed) }
    assert_equal ["/rbenv", "http://proxy:8080", "1", ""], env.values_at("RBENV_ROOT", "HTTPS_PROXY", "CLAUDE_CODE_SUBPROCESS_ENV_SCRUB", "GIT_CONFIG_VALUE_0")
    assert_empty env.keys & %w[GITHUB_TOKEN LINEAR_API_KEY]
  end

  def test_sandbox_denial_in_error_result_includes_actionable_hint
    body = JSON.generate({"type" => "result", "subtype" => "error_during_execution", "is_error" => true, "result" => "Operation not permitted writing /gems"})
    error = assert_raises(Giraffe::Error) { run_claude(sandboxed_profile, status: 1, stdout: body) }
    assert_includes error.message, "shell_writes"
    assert_includes error.message, "shell_domains"
    assert_includes error.message, '"build_sandbox": "off"'
  end

  def test_sandbox_startup_failure_on_stderr_reports_stderr_and_hint
    error = assert_raises(Giraffe::Error) { run_claude(sandboxed_profile, status: 1, stdout: "", stderr: "sandbox failed: failIfUnavailable") }
    assert_includes error.message, "failIfUnavailable"
    assert_includes error.message, '"build_sandbox": "off"'
  end

  def test_non_sandbox_failure_adds_no_sandbox_hint
    body = JSON.generate({"type" => "result", "subtype" => "error_during_execution", "is_error" => true, "result" => "usage limit reached"})
    error = assert_raises(Giraffe::Error) { run_claude(sandboxed_profile, status: 1, stdout: body) }
    refute_includes error.message, "build_sandbox"
  end

  def test_build_shell_prepends_target_repo_ruby_bin_while_preserving_git_credential_block
    Dir.mktmpdir do |dir|
      fake_bin = create_target_ruby(dir, version: "3.3.8")
      env = with_env("RBENV_ROOT" => File.join(dir, "rbenv")) { capture_env_in(sandboxed_profile, cwd: dir) }
      assert_equal [fake_bin, "1", ""], [env["PATH"].split(File::PATH_SEPARATOR).first, env["CLAUDE_CODE_SUBPROCESS_ENV_SCRUB"], env["GIT_CONFIG_VALUE_0"]]
    end
  end

  private

  def create_target_ruby(dir, version:)
    File.write(File.join(dir, ".ruby-version"), "#{version}\n")
    bin = File.join(dir, "rbenv", "versions", version, "bin")
    FileUtils.mkdir_p(bin)
    File.write(File.join(bin, "ruby"), "#!/bin/sh\n")
    bin
  end

  def capture_env_in(profile, cwd:)
    ok = JSON.generate({"type" => "result", "subtype" => "success", "is_error" => false, "structured_output" => {"output" => {}}, "total_cost_usd" => 0.1, "num_turns" => 1})
    command = StubCommand.new({"status" => 0, "stdout" => ok, "stderr" => ""})
    Giraffe::Runners::Claude.new(config, command: command).call(Giraffe::Runners::Task.new(step: "build", prompt: "p", schema: {}, cwd: cwd, writable: true, budget_usd: 2, profile: profile))
    command.requests.last.last[:env]
  end

  def sandboxed_profile = Profile.sandboxed(writes: ["~/.gem"], domains: ["rubygems.org"], hidden: ["~/.ssh"])

  def capture_env(profile)
    ok = JSON.generate({"type" => "result", "subtype" => "success", "is_error" => false, "structured_output" => {"output" => {}}, "total_cost_usd" => 0.1, "num_turns" => 1})
    command = StubCommand.new({"status" => 0, "stdout" => ok, "stderr" => ""})
    Giraffe::Runners::Claude.new(config, command: command).call(task(profile))
    command.requests.last.last[:env]
  end

  def run_claude(profile, status:, stdout:, stderr: "")
    command = StubCommand.new({"status" => status, "stdout" => stdout, "stderr" => stderr})
    Giraffe::Runners::Claude.new(config, command: command).call(task(profile))
  end

  def with_env(values)
    saved = ENV.to_h.slice(*values.keys)
    ENV.update(values)
    yield
  ensure
    values.each_key { |key| saved.key?(key) ? ENV[key] = saved[key] : ENV.delete(key) }
  end
end
