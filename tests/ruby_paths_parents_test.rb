# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require_relative "../lib/giraffe/sandbox/ruby_paths"
require_relative "../lib/giraffe/runners/claude"
require_relative "../lib/giraffe/runners/tool_profile"
require_relative "../lib/giraffe/runners/task"

class RubyPathsParentsTest < Minitest::Test
  PARENTS = %w[.local/share/mise/installs/ruby .rbenv/versions .asdf/installs/ruby .rvm/rubies .rubies].freeze
  ANCESTORS = [".local", ".local/share", ".config", "."].freeze

  def test_readable_includes_manager_parents
    with_home { |home, paths| PARENTS.each { |rel| assert_includes paths.readable, File.join(home, rel) } }
  end

  def test_readable_excludes_ancestors_and_opt_rubies
    with_home do |home, paths|
      ANCESTORS.each { |rel| refute_includes paths.readable, File.expand_path(rel, home) }
      refute_includes paths.readable, "/opt/rubies"
    end
  end

  def test_unreadable_manager_dir_does_not_raise
    skip "root ignores modes" if Process.uid.zero?
    with_home do |home, paths|
      with_locked(File.join(home, ".rbenv/versions")) { assert_includes paths.readable, File.join(home, ".asdf/installs/ruby/3.4.2") }
    end
  end

  def test_target_ruby_skips_unreadable_manager_dir
    skip "root ignores modes" if Process.uid.zero?
    with_home do |home, _paths|
      bin = install_ruby(home)
      with_locked(File.join(home, ".rbenv/versions")) { assert_equal bin, target_bin(home) }
    end
  end

  private

  def target_bin(home) = Giraffe::Sandbox::TargetRuby.new(cwd: home, env: {}, home: home).bin_dir

  def install_ruby(home)
    File.write(File.join(home, ".ruby-version"), "3.4.2\n")
    bin = File.join(home, ".asdf/installs/ruby/3.4.2/bin")
    FileUtils.mkdir_p(bin)
    FileUtils.touch(File.join(bin, "ruby"))
    bin
  end

  def with_locked(dir)
    File.chmod(0o000, dir)
    yield
  ensure
    File.chmod(0o755, dir)
  end

  def with_home
    Dir.mktmpdir("giraffe-parents") do |tmp|
      home = File.realpath(tmp)
      PARENTS.each { |rel| FileUtils.mkdir_p(File.join(home, rel, "3.4.2")) }
      yield home, Giraffe::Sandbox::RubyPaths.new(cwd: home, env: {}, home: home)
    end
  end
end

class SandboxedGitHooksEnvTest < Minitest::Test
  def test_sandboxed_profile_neutralizes_hooks_after_credential_helper
    env = environment(profile(sandbox: {"enabled" => true}))
    assert_equal "2", env["GIT_CONFIG_COUNT"]
    assert_equal ["credential.helper", ""], [env["GIT_CONFIG_KEY_0"], env["GIT_CONFIG_VALUE_0"]]
    assert_equal ["core.hooksPath", "/dev/null"], [env["GIT_CONFIG_KEY_1"], env["GIT_CONFIG_VALUE_1"]]
  end

  def test_unsandboxed_profile_keeps_todays_env
    env = environment(profile(sandbox: :off))
    assert_equal "1", env["GIT_CONFIG_COUNT"]
    refute env.key?("GIT_CONFIG_KEY_1")
  end

  private

  def profile(sandbox:) = Giraffe::Runners::ToolProfile.new(bash: [], subagents: nil, effort: nil, sandbox: sandbox)

  def task(profile)
    Giraffe::Runners::Task.new(step: "BUILD", prompt: "p", schema: {}, cwd: Dir.pwd, writable: true, budget_usd: 1, profile: profile, model: nil, max_turns: nil)
  end

  # Runs a call through a fake command and returns the environment claude was started with.
  def environment(profile)
    command = FakeCommand.new
    Giraffe::Runners::Claude.new({"claude_bin" => "claude", "call_timeout" => 1, "model" => "m", "max_turns" => 1}, command: command).call(task(profile))
    command.env
  end
end

class FakeCommand
  attr_reader :env

  def run!(*_args, **_opts) = "2.1.400"

  def capture(_argv, **opts)
    @env = opts[:env]
    {"status" => 0, "stdout" => JSON.generate("type" => "result", "subtype" => "success", "structured_output" => {"output" => {}})}
  end
end
