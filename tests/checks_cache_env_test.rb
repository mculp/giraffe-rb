# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "../lib/giraffe/config"
require_relative "../lib/giraffe/checks"

class ChecksCacheEnvTest < Minitest::Test
  def test_engine_paths_come_from_the_running_engine_and_preserve_configured_path_entries
    root = File.realpath("..", __dir__)
    overrides = {"GIRAFFE_ROOT" => "wrong", "GIRAFFE_RUBY" => "wrong", "PATH" => ["", "first", File.join(root, "bin"), "last", "first", "", ""].join(File::PATH_SEPARATOR)}
    seen = Dir.mktmpdir { |dir| capture_env(dir, check_env: overrides) }
    assert_equal [root, RbConfig.ruby], seen.values_at("GIRAFFE_ROOT", "GIRAFFE_RUBY")
    assert_equal [File.join(root, "bin"), "", "first", "last", "first", "", ""], seen["PATH"].split(File::PATH_SEPARATOR, -1)
  end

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

  def test_custom_bundle_user_home_keeps_the_other_tmpdir_defaults
    Dir.mktmpdir do |dir|
      bundle = File.join(File.realpath(Dir.tmpdir), "giraffe-cache", "bundle")
      seen = capture_env(dir, check_env: {"BUNDLE_USER_HOME" => "/opt/bundle-home"})
      assert_equal ["/opt/bundle-home", *%w[config cache plugin].map { |name| File.join(bundle, name) }], seen.values_at(*BUNDLER_VARS)
    end
  end

  def test_explicit_bundle_user_config_overrides_its_default
    Dir.mktmpdir do |dir|
      seen = capture_env(dir, check_env: {"BUNDLE_USER_HOME" => "/opt/h", "BUNDLE_USER_CONFIG" => "/opt/c"})
      assert_equal ["/opt/h", "/opt/c"], seen.values_at(*BUNDLER_VARS.first(2))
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
