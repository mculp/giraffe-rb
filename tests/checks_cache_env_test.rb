# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "../lib/giraffe/config"
require_relative "../lib/giraffe/checks"

class ChecksCacheEnvTest < Minitest::Test
  def test_checks_directs_xdg_and_rubocop_cache_into_writable_tmpdir
    Dir.mktmpdir do |dir|
      seen, expected = capture_env(dir, check_env: {}), File.join(File.realpath(Dir.tmpdir), "giraffe-cache")
      assert_equal [expected, File.join(expected, "rubocop")], seen.values_at("XDG_CACHE_HOME", "RUBOCOP_CACHE_ROOT")
    end
  end

  def test_explicit_check_env_can_override_cache_directories
    Dir.mktmpdir do |dir|
      assert_equal "/tmp/custom-xdg", capture_env(dir, check_env: {"XDG_CACHE_HOME" => "/tmp/custom-xdg"})["XDG_CACHE_HOME"]
    end
  end

  def test_checks_direct_bundler_user_state_into_the_tmpdir_cache
    Dir.mktmpdir do |dir|
      bundle = File.join(File.realpath(Dir.tmpdir), "giraffe-cache", "bundle")
      expected = [bundle, *%w[config cache plugin].map { |name| File.join(bundle, name) }]
      assert_equal expected, capture_env(dir, check_env: {}).values_at(*BUNDLER_VARS)
    end
  end

  def test_check_env_overrides_each_cache_variable_and_ci_stays_set
    Dir.mktmpdir do |dir|
      custom = [*BUNDLER_VARS, "XDG_CACHE_HOME", "RUBOCOP_CACHE_ROOT"].to_h { |name| [name, File.join(dir, name.downcase)] }
      seen = capture_env(dir, check_env: custom.merge("CI" => "0"))
      assert_equal [custom, "1"], [seen.slice(*custom.keys), seen["CI"]]
    end
  end

  private

  BUNDLER_VARS = %w[BUNDLE_USER_HOME BUNDLE_USER_CONFIG BUNDLE_USER_CACHE BUNDLE_USER_PLUGIN].freeze

  def capture_env(dir, check_env:)
    seen = nil
    command = Object.new.tap { |cmd| cmd.define_singleton_method(:capture) { |_argv, env:, **| seen = env; {"status" => 0, "stdout" => "", "stderr" => ""} } }
    cfg = Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge("repo" => dir, "sandbox_checks" => false, "check_env" => check_env, "checks" => [["true"]], "spec_command" => ["true", "{spec}"]))
    Giraffe::Checks.new(cfg, command: command).run(dir)
    seen
  end
end
