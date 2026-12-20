# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require_relative "../lib/giraffe/sandbox/ruby_paths"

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
