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
    %w[2.6.10 3.3.6].each do |old_version|
      script = <<~RUBY
        $VERBOSE = nil
        Object.send(:remove_const, :RUBY_VERSION)
        RUBY_VERSION = #{old_version.inspect}
        load #{BIN.inspect}
      RUBY
      stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-e", script)
      refute status.success?, "expected bin/giraffe to fail on Ruby #{old_version}"
      assert_equal "", stdout
      refute_includes stderr, "SyntaxError"
      assert_includes stderr, "Ruby >= 3.4"
      assert_includes stderr, old_version
      assert_includes stderr, ".ruby-version"
    end
  end

  def test_bin_giraffe_under_system_ruby_when_older_than_3_4
    system_ruby = "/usr/bin/ruby"
    return unless File.executable?(system_ruby)

    ver, _, ver_status = Open3.capture3(system_ruby, "-e", "puts RUBY_VERSION")
    return unless ver_status.success?
    major, minor = ver.strip.split(".").map(&:to_i)
    return if major > 3 || (major == 3 && minor >= 4)

    stdout, stderr, status = Open3.capture3(system_ruby, BIN, "--help")
    refute status.success?
    assert_equal "", stdout
    refute_includes stderr, "SyntaxError"
    assert_includes stderr, "Ruby >= 3.4"
    assert_includes stderr, ver.strip
    assert_includes stderr, ".ruby-version"
  end
end
