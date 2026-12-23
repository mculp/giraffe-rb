# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "rbconfig"
require_relative "../lib/giraffe/steps/reproduce/probe"

# Pins which probe file and interpreter REPRODUCE uses for each kind of checked-out project.
class ReproduceProbeTest < Minitest::Test
  FakeGit = Struct.new(:tree) do
    def at_commit(_repo, sha:) = (sha && yield(tree))
  end

  class FakeChecks
    attr_reader :commands

    def run(_dir, commands:)
      @commands = commands
      [{"command" => "raw", "exit_code" => 0, "excerpt" => "x"}]
    end
  end

  def test_a_ruby_project_without_a_manifest_stores_probe_rb_and_runs_ruby
    stored, command, result = probe_in([])
    assert_equal ["probe.rb"], stored
    assert_equal RbConfig.ruby, command.first
    assert_equal "ruby stored-probe.rb", result["command"]
  end

  def test_a_node_project_stores_probe_mjs_and_runs_node
    stored, command, result = probe_in(["package.json"])
    assert_equal ["probe.mjs"], stored
    assert_equal "node", command.first
    assert_equal "node stored-probe.mjs", result["command"]
  end

  def test_a_gemfile_beside_a_manifest_stays_ruby
    stored, command, result = probe_in(["package.json", "Gemfile"])
    assert_equal ["probe.rb"], stored
    assert_equal RbConfig.ruby, command.first
    assert_equal "ruby stored-probe.rb", result["command"]
  end

  def test_a_gemspec_beside_a_manifest_stays_ruby
    stored, command, = probe_in(["package.json", "thing.gemspec"])
    assert_equal ["probe.rb"], stored
    assert_equal RbConfig.ruby, command.first
  end

  def test_a_subdir_config_is_detected_from_the_subdir
    stored, command, result = Dir.mktmpdir { |base| subdir_probe(base) }
    assert_equal [["probe.mjs"], "node"], [stored, command.first]
    assert_equal "node stored-probe.mjs", result["command"]
  end

  def test_a_bracketed_package_path_still_detects_gemfile_beside_manifest
    stored, command, result = Dir.mktmpdir { |base| bracketed_ruby_probe(base) }
    assert_equal [["probe.rb"], RbConfig.ruby, "ruby stored-probe.rb"], [stored, command.first, result["command"]]
  end

  def test_a_python_package_uses_the_environment_at_the_checkouts_root_unless_it_has_its_own
    Dir.mktmpdir do |base|
      assert_equal python_in(base, dir: "."), python_probe_program(base)
      assert_equal python_in(base, dir: "app"), python_probe_program(base)
    end
  end

  private def python_in(base, dir:)
    File.expand_path(".venv/bin/python3", File.join(base, "tree", dir)).tap do |path|
      FileUtils.mkdir_p(File.dirname(path))
      FileUtils.touch(path)
    end
  end

  private def python_probe_program(base)
    FileUtils.mkdir_p(File.join(base, "tree/app"))
    FileUtils.touch(File.join(base, "tree/app/pyproject.toml"))
    run_probe(files: [], base: base, subdir: "app")[1].first
  end

  def test_probe_files_keep_their_private_modes
    Dir.mktmpdir do |base|
      probe_in(["package.json"], base: base)
      dir = File.join(base, "probe")
      assert_equal [0o700, 0o600], [dir, File.join(dir, "probe.mjs")].map { |path| File.stat(path).mode & 0o777 }
    end
  end

  private def subdir_probe(base)
    FileUtils.mkdir_p(File.join(base, "tree", "web"))
    FileUtils.touch([File.join(base, "tree", "Gemfile"), File.join(base, "tree", "web", "package.json")])
    run_probe(files: [], base: base, subdir: "web")
  end

  private def bracketed_ruby_probe(base)
    FileUtils.mkdir_p(File.join(base, "tree", "app[web]"))
    FileUtils.touch([File.join(base, "tree", "app[web]", "package.json"), File.join(base, "tree", "app[web]", "Gemfile")])
    run_probe(files: [], base: base, subdir: "app[web]")
  end

  private def probe_in(files, base: nil)
    base ? run_probe(files: files, base: base) : Dir.mktmpdir { |dir| run_probe(files: files, base: dir) }
  end

  private def run_probe(files:, base:, subdir: nil)
    tree = File.join(base, "tree").tap { |path| FileUtils.mkdir_p(path) }
    files.each { |file| File.write(File.join(tree, file), "") }
    checks = FakeChecks.new
    result = probe_for(tree: tree, base: base, checks: checks, subdir: subdir).run("src\n", repo: base, sha: "x")
    [Dir.children(File.join(base, "probe")), checks.commands.first, result]
  end

  private def probe_for(tree:, base:, checks:, subdir: nil)
    Giraffe::Steps::Reproduce::Probe.new(git: FakeGit.new(tree), checks: checks, directory: File.join(base, "probe"), config: {"repo_subdir" => subdir})
  end
end
