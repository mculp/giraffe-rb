# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "rbconfig"

class RubyVersionGuardTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  BIN = File.join(ROOT, "bin/giraffe")

  def test_ruby_version_file_declares_ruby_3_4_toolchain
    path = File.join(ROOT, ".ruby-version")
    assert File.file?(path), "expected .ruby-version at repository root"
    version = File.read(path).strip
    assert_match(/\A3\.4\.\d+\z/, version)
  end

  def test_bin_giraffe_fails_fast_on_older_ruby_versions
    %w[2.6.10 3.2.9].each do |old_version|
      script = pretend_ruby_version(old_version: old_version)
      assert_ruby_refused(script: script, old_version: old_version)
    end
  end

  RUBY_VERSION_SCRIPT = ->(old_version:) { <<~RUBY }
      $VERBOSE = nil
      Object.class_eval { remove_const(:RUBY_VERSION) }
      RUBY_VERSION = #{old_version.inspect}
      load #{BIN.inspect}
    RUBY

  private def pretend_ruby_version(old_version:)
    RUBY_VERSION_SCRIPT.call(old_version: old_version)
  end

  private def assert_ruby_refused(script:, old_version:)
    stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-e", script)
    refute status.success?, "expected bin/giraffe to fail on Ruby #{old_version}"
    assert_equal "", stdout
    refute_includes stderr, "SyntaxError"
    assert_version_diagnostic(stderr, version: old_version)
  end

  def test_bin_giraffe_under_system_ruby_when_older_than_3_3
    system_ruby, ver = old_system_ruby_version

    assert_system_ruby_refused(system_ruby: system_ruby, ver: ver) if ver
  end

  private def old_system_ruby_version
    system_ruby = "/usr/bin/ruby"
    return unless File.executable?(system_ruby)

    ver, _, ver_status = Open3.capture3(system_ruby, "-e", "puts RUBY_VERSION")
    [system_ruby, ver] if ver_status.success? && unsupported_version?(ver)
  end

  private def unsupported_version?(version)
    major, minor = version.strip.split(".").map(&:to_i)
    major < 3 || (major == 3 && minor < 3)
  end

  private def assert_system_ruby_refused(system_ruby:, ver:)
    stdout, stderr, status = Open3.capture3(system_ruby, BIN, "--help")
    refute status.success?
    assert_equal "", stdout
    refute_includes stderr, "SyntaxError"
    assert_version_diagnostic(stderr, version: ver.strip)
  end
  private def assert_version_diagnostic(stderr, version:)
    assert_includes stderr, "Ruby >= 3.3"
    assert_includes stderr, version
    assert_includes stderr, ".ruby-version"
  end
end
