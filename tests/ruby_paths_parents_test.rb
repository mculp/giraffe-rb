# frozen_string_literal: true

require "fileutils"
require "json"
require "minitest/autorun"
require "open3"
require "tmpdir"
require_relative "../lib/giraffe/runners/claude"
require_relative "../lib/giraffe/runners/task"
require_relative "../lib/giraffe/sandbox/claude_shell"
require_relative "../lib/giraffe/sandbox/ruby_paths"
require_relative "../lib/giraffe/sandbox/target_ruby"

# A sandboxed build must be able to read the directories that hold Ruby installs, without the home directory or any
# credential store opening with them, and git must not trip over a global hooks directory it cannot read.
module RubyParentsFixture
  PARENTS = {
    mise: ".local/share/mise/installs/ruby", rbenv: ".rbenv/versions", asdf: ".asdf/installs/ruby",
    rvm: ".rvm/rubies", rubies: ".rubies"
  }.freeze
  VERSIONS = {mise: "3.4.2", rbenv: "3.4.2", asdf: "3.4.2", rvm: "ruby-3.4.2", rubies: "ruby-3.4.2"}.freeze
  FORBIDDEN = [".", ".local", ".local/share", ".config"].freeze
  CREDENTIALS = %w[.ssh .aws .config/gh .claude .git-credentials .netrc .npmrc .docker .gnupg].freeze

  def setup
    tmp = File.realpath(Dir.mktmpdir("giraffe-parents"))
    home = File.join(tmp, "home")
    install_all(home)
    {tmp: tmp, home: home, cwd: File.join(home, "work").tap { |dir| FileUtils.mkdir_p(dir) }}.each { |name, value| define_singleton_method(name) { value } }
  end

  def teardown
    chmod_tree(tmp)
    FileUtils.remove_entry(tmp)
  end

  private

  def install_all(home) = PARENTS.each { |manager, rel| install_fake_ruby(File.join(home, rel, VERSIONS.fetch(manager))) }

  def install_fake_ruby(dir)
    bin = File.join(dir, "bin")
    FileUtils.mkdir_p(bin)
    File.write(File.join(bin, "ruby"), "#!/bin/sh\necho fake\n")
    File.chmod(0o755, File.join(bin, "ruby"))
    bin
  end

  def chmod_tree(root)
    Dir.glob(File.join(root, "**", "*"), File::FNM_DOTMATCH).each { |path| File.chmod(0o755, path) if File.directory?(path) && !File.symlink?(path) }
  end

  def parent_paths = PARENTS.values.map { |rel| File.join(home, rel) }
  def forbidden_paths = [*FORBIDDEN, *CREDENTIALS].map { |rel| File.expand_path(rel, home) }
  def ruby_paths(env: {}) = Giraffe::Sandbox::RubyPaths.new(cwd: cwd, env: env, home: home)
end

class RubyPathsParentsTest < Minitest::Test
  include RubyParentsFixture

  def test_readable_includes_each_existing_manager_parent
    assert_empty parent_paths - ruby_paths.readable
  end

  def test_readable_and_writable_never_include_home_ancestors_or_credentials
    paths = ruby_paths
    assert_empty forbidden_paths & paths.readable
    assert_empty forbidden_paths & paths.writable
  end

  def test_writable_does_not_gain_the_manager_parents
    assert_empty parent_paths & ruby_paths.writable
  end

  def test_a_parent_that_does_not_exist_is_not_listed
    FileUtils.rm_rf(File.join(home, ".rbenv"))
    readable = ruby_paths.readable
    refute_includes readable, File.join(home, ".rbenv/versions")
    assert_includes readable, File.join(home, ".rubies")
  end
end

class ClaudeShellParentsTest < Minitest::Test
  include RubyParentsFixture

  def test_profile_keeps_the_parents_readable_and_never_opens_home_or_credentials
    allowed = filesystem.fetch("allowRead")
    assert_empty parent_paths - allowed
    assert_empty forbidden_paths & allowed
    assert_empty forbidden_paths & filesystem.fetch("allowWrite")
  end

  def test_profile_still_hides_the_home_directory
    assert_includes filesystem.fetch("denyRead"), "~/"
  end

  private

  def filesystem
    Giraffe::Sandbox::ClaudeShell.new({"build_sandbox" => "standard", "shell_domains" => []}, env: {}, home: home).profile(cwd).sandbox.fetch("filesystem")
  end
end

class UnreadableManagerDirTest < Minitest::Test
  include RubyParentsFixture

  def test_an_unreadable_manager_directory_does_not_raise_and_other_installs_are_found
    skip "root ignores file modes" if Process.uid.zero?
    lock(".rbenv/versions")
    assert_includes ruby_paths.readable, File.join(home, ".asdf/installs/ruby/3.4.2")
    assert_equal mise_bin, target_bin
  end

  def test_target_ruby_survives_an_unreadable_manager_directory
    skip "root ignores file modes" if Process.uid.zero?
    lock(".local/share/mise/installs/ruby", ".rbenv/versions")
    assert_equal File.join(home, ".asdf/installs/ruby/3.4.2/bin"), target_bin
  end

  private

  def mise_bin = File.join(home, ".local/share/mise/installs/ruby/3.4.2/bin")

  def target_bin
    File.write(File.join(cwd, ".ruby-version"), "3.4.2\n")
    Giraffe::Sandbox::TargetRuby.new(cwd: cwd, env: {}, home: home).bin_dir
  end

  def lock(*rels) = rels.each { |rel| File.chmod(0o000, File.join(home, rel)) }
end

class SandboxedGitHooksEnvTest < Minitest::Test
  include RubyParentsFixture

  OK = JSON.generate({"type" => "result", "subtype" => "success", "is_error" => false, "structured_output" => {"output" => {}}, "total_cost_usd" => 0.1, "num_turns" => 1})

  class Recorder
    attr_reader :env

    def run!(*, **) = "2.1.318 (Claude Code)"

    def capture(_argv, **options)
      @env = options[:env]
      {"status" => 0, "stdout" => OK, "stderr" => ""}
    end
  end

  def config = {"claude_bin" => "claude", "max_turns" => 10, "call_timeout" => 60, "model" => "opus"}

  def test_sandboxed_env_keeps_the_credential_helper_and_adds_a_null_hooks_path
    env = build_env("standard")
    assert_equal ["2", "credential.helper", "", "core.hooksPath", "/dev/null"],
      env.values_at("GIT_CONFIG_COUNT", "GIT_CONFIG_KEY_0", "GIT_CONFIG_VALUE_0", "GIT_CONFIG_KEY_1", "GIT_CONFIG_VALUE_1")
  end

  def test_an_inherited_global_hooks_path_under_a_hidden_config_dir_is_overridden
    hooks = File.join(home, ".config", "some-tool", "git-hooks")
    global = write_global_hooks(hooks)
    assert_equal hooks, git_hooks_path(global_env(global))
    assert_equal "/dev/null", git_hooks_path(git_config_env.merge(global_env(global)))
    refute_includes shell_filesystem.fetch("allowRead"), File.join(home, ".config")
  end

  def test_build_sandbox_off_adds_no_hooks_path
    env = build_env("off")
    assert_equal "1", env["GIT_CONFIG_COUNT"]
    assert_nil env["GIT_CONFIG_KEY_1"]
    assert_nil env["GIT_CONFIG_VALUE_1"]
  end

  private

  def build_env(mode)
    profile = Giraffe::Sandbox::ClaudeShell.new({"build_sandbox" => mode, "shell_domains" => []}, env: {}, home: home).profile(cwd)
    command = Recorder.new
    task = Giraffe::Runners::Task.new(step: "build", prompt: "p", schema: {}, cwd: cwd, writable: true, budget_usd: 2, profile: profile)
    Giraffe::Runners::Claude.new(config, command: command).call(task)
    command.env
  end

  def write_global_hooks(hooks)
    FileUtils.mkdir_p(hooks)
    File.join(tmp, "gitconfig").tap { |path| File.write(path, "[core]\n\thooksPath = #{hooks}\n") }
  end

  def git_config_env = build_env("standard").select { |key, _| key.start_with?("GIT_CONFIG_") }

  def global_env(global) = {"GIT_CONFIG_GLOBAL" => global, "GIT_CONFIG_NOSYSTEM" => "1"}

  def shell_filesystem
    Giraffe::Sandbox::ClaudeShell.new({"shell_domains" => []}, env: {}, home: home).profile(cwd).sandbox.fetch("filesystem")
  end

  def git_hooks_path(env)
    out, _status = Open3.capture2(env, "git", "config", "--get", "core.hooksPath", chdir: tmp)
    out.strip
  end
end
