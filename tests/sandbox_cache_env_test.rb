# frozen_string_literal: true

require "fileutils"
require "json"
require "minitest/autorun"
require "tmpdir"
require_relative "../lib/giraffe/config"
require_relative "../lib/giraffe/runners/claude"
require_relative "../lib/giraffe/runners/task"
require_relative "../lib/giraffe/sandbox/claude_shell"

# A sandboxed shell cannot touch the home folder, so Bundler, RuboCop and XDG user state must be steered into one
# writable temporary directory, and that directory must be the only thing the sandbox opens up for it.
module CacheEnvFixture
  CACHE_VARS = %w[XDG_CACHE_HOME RUBOCOP_CACHE_ROOT BUNDLE_USER_HOME BUNDLE_USER_CONFIG BUNDLE_USER_CACHE BUNDLE_USER_PLUGIN].freeze

  # Records the environment each call to claude is given, and answers as a finished call would.
  class RecordingCommand
    attr_reader :envs

    def initialize = @envs = []
    def run!(*, **) = "2.1.312 (Claude Code)"

    def capture(_argv, env:, **)
      envs << env
      {"status" => 0, "stderr" => "", "stdout" => JSON.generate("type" => "result", "subtype" => "success", "is_error" => false, "structured_output" => {"output" => {}})}
    end
  end

  def setup
    saved = ENV.to_h
    tmp = File.realpath(Dir.mktmpdir("giraffe-envtest"))
    FileUtils.mkdir_p(File.join(tmp, "fake-home", ".bundle"))
    {tmp: tmp, home: File.join(tmp, "fake-home"), saved: saved}.each { |name, value| define_singleton_method(name) { value } }
    seed_host_env
  end

  def teardown
    ENV.replace(saved)
    FileUtils.remove_entry(tmp)
  end

  private

  def seed_host_env
    bundle = File.join(home, ".bundle")
    ENV.update("BUNDLE_USER_HOME" => bundle, "BUNDLE_USER_CONFIG" => "#{bundle}/config", "BUNDLE_USER_CACHE" => "#{bundle}/cache",
               "BUNDLE_USER_PLUGIN" => "#{bundle}/plugin", "XDG_CACHE_HOME" => "#{home}/.cache", "BUNDLE_APP_CONFIG" => "#{tmp}/repo/.bundle")
  end

  def expected
    cache = File.join(File.realpath(Dir.tmpdir), "giraffe-cache")
    bundle = File.join(cache, "bundle")
    {"XDG_CACHE_HOME" => cache, "RUBOCOP_CACHE_ROOT" => File.join(cache, "rubocop"), "BUNDLE_USER_HOME" => bundle,
     "BUNDLE_USER_CONFIG" => File.join(bundle, "config"), "BUNDLE_USER_CACHE" => File.join(bundle, "cache"),
     "BUNDLE_USER_PLUGIN" => File.join(bundle, "plugin")}
  end

  def sandboxed = Giraffe::Runners::ToolProfile.sandboxed(writes: [tmp], domains: [], hidden: ["~/"], readable: [tmp])

  def env_for(profile)
    command = RecordingCommand.new
    task = Giraffe::Runners::Task.new(step: "build", prompt: "go", schema: {"type" => "object"}, cwd: tmp, budget_usd: 1.0, profile: profile)
    Giraffe::Runners::Claude.new(Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge("repo" => tmp, "checks" => [["true"]], "spec_command" => ["true", "{spec}"])), command: command).call(task)
    command.envs.last
  end
end

class SandboxCacheEnvTest < Minitest::Test
  include CacheEnvFixture

  def test_a_sandboxed_shell_gets_all_six_variables_under_the_temporary_cache
    assert_equal expected, env_for(sandboxed).slice(*CACHE_VARS)
  end

  def test_inherited_host_values_are_overridden
    env_for(sandboxed).slice(*CACHE_VARS).each { |name, value| refute_includes value, home, name }
  end

  def test_the_project_bundler_config_is_left_alone
    assert_equal "#{tmp}/repo/.bundle", env_for(sandboxed)["BUNDLE_APP_CONFIG"]
  end

  def test_an_unsandboxed_shell_keeps_inherited_values
    env = env_for(Giraffe::Runners::ToolProfile.unsandboxed)
    assert_equal ENV.to_h.slice("XDG_CACHE_HOME", "BUNDLE_USER_HOME", "BUNDLE_USER_CONFIG"), env.slice("XDG_CACHE_HOME", "BUNDLE_USER_HOME", "BUNDLE_USER_CONFIG")
    refute env.values.any? { |value| value.include?("giraffe-cache") }
  end

  def test_a_profile_without_a_shell_gets_no_cache_values
    ENV["BUNDLE_USER_HOME"] = "#{home}/.bundle"
    env = env_for(Giraffe::Runners::ToolProfile.new)
    assert_equal Giraffe::Command::BASE_ENV.select { |name| ENV.key?(name) }.sort, env.keys.grep_v(/\ACLAUDE_CODE_|\AANTHROPIC_/).sort
    refute env.values.any? { |value| value.include?("giraffe-cache") }
    refute_includes env.keys, "BUNDLE_USER_HOME"
  end
end

class ClaudeShellCacheTest < Minitest::Test
  include CacheEnvFixture

  def test_standard_profile_opens_only_the_cache_and_keeps_the_home_hidden = assert_cache_open_and_home_hidden("standard")
  def test_strict_profile_opens_only_the_cache_and_keeps_the_home_hidden = assert_cache_open_and_home_hidden("strict")

  private

  def assert_cache_open_and_home_hidden(mode)
    fs = filesystem(mode)
    assert_includes fs["allowWrite"], expected["XDG_CACHE_HOME"]
    assert_includes fs["allowRead"], expected["XDG_CACHE_HOME"]
    assert_includes fs["denyRead"], "~/"
    assert_includes fs["denyRead"], File.join(home, ".ssh")
  end

  def filesystem(mode)
    Giraffe::Sandbox::ClaudeShell.new({"build_sandbox" => mode, "shell_domains" => []}, env: {}, home: home).profile(tmp).sandbox["filesystem"]
  end
end
