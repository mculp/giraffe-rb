# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "../lib/giraffe/runners/claude"
require_relative "../lib/giraffe/runners/task"
require_relative "../lib/giraffe/runners/tool_profile"
require_relative "../lib/giraffe/sandbox/claude_shell"

# A sandboxed shell cannot touch the home folder, so Bundler, RuboCop and XDG caches move to a temporary directory.
class SandboxCacheEnvTest < Minitest::Test
  KEYS = %w[XDG_CACHE_HOME RUBOCOP_CACHE_ROOT BUNDLE_USER_HOME BUNDLE_USER_CONFIG BUNDLE_USER_CACHE BUNDLE_USER_PLUGIN].freeze
  OK = JSON.generate("type" => "result", "subtype" => "success", "is_error" => false, "structured_output" => {"output" => {}})

  CONFIG = {"claude_bin" => "claude", "max_turns" => 10, "call_timeout" => 60, "model" => "opus"}.freeze

  class Recorder
    attr_reader :env

    def run!(*, **) = "2.1.318 (Claude Code)"

    def capture(_argv, **options)
      @env = options[:env]
      {"status" => 0, "stdout" => OK, "stderr" => ""}
    end
  end

  def test_shell_profile_allows_cache_dir_in_both_modes_and_keeps_home_hidden
    %w[standard strict].each { |mode| assert_cache_allowed(shell_filesystem(mode)) }
  end

  def assert_cache_allowed(fs)
    cache = File.join(File.realpath(Dir.tmpdir), "giraffe-cache")
    assert_includes fs["allowWrite"], cache
    assert_includes fs["allowRead"], cache
    assert_includes fs["denyRead"], "~/"
  end

  def shell_filesystem(mode)
    Giraffe::Sandbox::ClaudeShell.new({"build_sandbox" => mode, "shell_domains" => []}).profile(Dir.pwd).sandbox["filesystem"]
  end

  def test_sandboxed_env_redirects_every_cache_variable_and_keeps_app_config
    env = with_host_env { shell_env(sandboxed) }
    cache = File.join(File.realpath(Dir.tmpdir), "giraffe-cache")
    KEYS.each { |key| assert env[key].start_with?(cache), "#{key}=#{env[key]}" }
    assert_equal "/repo/.bundle", env["BUNDLE_APP_CONFIG"]
  end

  def test_unsandboxed_shell_keeps_inherited_values
    env = with_host_env { shell_env(Giraffe::Runners::ToolProfile.unsandboxed) }
    (KEYS - ["RUBOCOP_CACHE_ROOT"]).each { |key| assert_equal File.join(Dir.home, ".host", key), env[key] }
    assert_nil env["RUBOCOP_CACHE_ROOT"]
  end

  private

  def sandboxed = Giraffe::Runners::ToolProfile.sandboxed(writes: [Dir.pwd], domains: [], hidden: ["~/"], readable: [Dir.pwd])

  def shell_env(profile)
    Recorder.new.tap { |recorder| Giraffe::Runners::Claude.new(CONFIG, command: recorder).call(task(profile)) }.env
  end

  def task(profile) = Giraffe::Runners::Task.new(step: "build", prompt: "p", schema: {}, cwd: Dir.pwd, writable: true, budget_usd: 2, profile: profile)

  def with_host_env
    saved = ENV.to_h
    ENV.update(KEYS.to_h { |key| [key, File.join(Dir.home, ".host", key)] }.merge("BUNDLE_APP_CONFIG" => "/repo/.bundle"))
    yield
  ensure
    ENV.replace(saved)
  end
end
