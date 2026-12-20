# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require_relative "../lib/giraffe"
require_relative "../lib/giraffe/init"

class InitOrcaPluginDetectionTest < Minitest::Test
  NODE_SPEC = ["node", "--test", "{spec}"].freeze

  attr_reader :root, :bin

  def setup
    @root = Dir.mktmpdir("init-orca")
    @bin = File.join(root, "fakebin")
    FileUtils.mkdir_p(bin)
  end

  def teardown = FileUtils.remove_entry(root)

  def test_orca_repo_with_bin_test_and_ruby_helper_is_not_ruby
    result = detect(orca_repo(bin_test: true, helper: true))
    assert_equal "orca_plugin", result["stack"]
    assert_equal [["bin/test"]], result["checks"]
    assert_equal NODE_SPEC, result["spec_command"]
    assert_equal [], result["lint"]
  end

  def test_orca_repo_uses_orca_commands_when_on_path
    make_orca
    result = detect(orca_repo)
    assert_equal [%w[orca plugin validate .], %w[orca plugin test . --json]], result["checks"]
  end

  def test_orca_repo_falls_back_to_node_test_without_orca
    result = detect(orca_repo)
    assert_equal [%w[node --test]], result["checks"]
    assert_equal NODE_SPEC, result["spec_command"]
  end

  def test_orca_repo_without_any_tests_has_no_checks_or_spec_command
    dir = new_repo(name: "bare", files: {"orca-plugin.json" => "{}"})
    result = detect(dir)
    assert_equal [], result["checks"]
    refute result.key?("spec_command")
  end

  def test_package_json_less_node_esm_with_and_without_bin_test
    with = detect(esm_repo(name: "with", bin_test: true))
    without = detect(esm_repo(name: "without", bin_test: false))
    assert_equal ["node", [["bin/test"]], NODE_SPEC], with.values_at("stack", "checks", "spec_command")
    assert_equal ["node", [%w[node --test]], NODE_SPEC], without.values_at("stack", "checks", "spec_command")
  end

  def test_bare_bin_test_and_readme_stays_ruby
    dir = new_repo(name: "bare-ruby", files: {"bin/test" => "#!/bin/sh\n", "README.md" => "x\n"})
    File.chmod(0o755, File.join(dir, "bin/test"))
    assert_equal "ruby", detect(dir)["stack"]
  end

  def test_ruby_markers_keep_mjs_repo_ruby
    dir = esm_repo(name: "rubyish", bin_test: false)
    File.write(File.join(dir, "Gemfile"), "source 'https://rubygems.org'\n")
    assert_equal "ruby", detect(dir)["stack"]
  end

  def test_package_json_repo_is_unchanged
    dir = new_repo(name: "pkg", files: {"package.json" => '{"scripts":{"test":"vitest run"}}', "worker.mjs" => ""})
    result = detect(dir)
    assert_equal "node", result["stack"]
    assert_equal %w[npx vitest run {spec}], result["spec_command"]
  end

  def test_detect_commands_accepts_env
    result = Giraffe::Init::StackDetector.detect_commands(orca_repo, env: {"PATH" => bin})
    assert_equal "orca_plugin", result["stack"]
  end

  private

  def detect(dir)
    Giraffe::Init::StackDetector.new(dir, env: {"PATH" => bin}).commands
  end

  def make_orca
    File.write(File.join(bin, "orca"), "#!/bin/sh\n")
    File.chmod(0o755, File.join(bin, "orca"))
  end

  def orca_repo(bin_test: false, helper: false)
    files = {"orca-plugin.json" => "{}", "worker.mjs" => "", "tests/worker.test.mjs" => ""}
    files["tests/panel_test.rb"] = "" if helper
    files["bin/test"] = "#!/bin/sh\n" if bin_test
    new_repo(name: "orca-#{bin_test}-#{helper}", files: files)
  end

  def esm_repo(name:, bin_test:)
    files = {"worker.mjs" => "", "tests/worker.test.mjs" => ""}
    files["bin/test"] = "#!/bin/sh\n" if bin_test
    new_repo(name: name, files: files)
  end

  def new_repo(name:, files:)
    File.join(root, name).tap { |dir| files.each { |entry| write_file(dir: dir, entry: entry) } }
  end

  def write_file(dir:, entry:)
    rel, body = entry
    full = File.join(dir, rel)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, body)
    File.chmod(0o755, full) if rel == "bin/test"
  end
end
