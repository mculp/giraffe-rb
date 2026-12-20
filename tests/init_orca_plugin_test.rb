# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require_relative "../lib/giraffe/init/orca_plugin_detector"
require_relative "../lib/giraffe/init/node_esm_detector"

class InitOrcaPluginDetectorTest < Minitest::Test
  PLAIN = "import test from 'node:test'\n"
  SDK = "import { test } from \"orca/testing\"\n"

  attr_accessor :dir

  def setup = self.dir = Dir.mktmpdir("orca-plugin")
  def teardown = FileUtils.remove_entry(dir)

  def put(rel, content: "", exec: false)
    full = File.join(dir, rel)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, content)
    File.chmod(0o755, full) if exec
  end

  def detect(path = "") = Giraffe::Init::OrcaPluginDetector.detect(dir, env: {"PATH" => path})

  def fake_orca
    bin = File.join(dir, "fakebin")
    FileUtils.mkdir_p(bin)
    File.write(File.join(bin, "orca"), "#!/bin/sh\n")
    File.chmod(0o755, File.join(bin, "orca"))
    bin
  end

  def plugin_with_bin_test
    put("orca-plugin.json", content: "{}")
    put("tests/worker.test.mjs", content: PLAIN)
    put("tests/panel_test.rb")
    put("bin/test", content: "#!/bin/sh\n", exec: true)
  end

  def test_nil_without_manifest
    put("tests/a.test.mjs", content: PLAIN)
    assert_nil detect
  end

  def test_bin_test_wins_over_ruby_helper
    plugin_with_bin_test
    got = detect(fake_orca)
    assert_equal ["orca_plugin", [["bin/test"]], []], got.values_at("stack", "checks", "lint")
    assert_equal %w[node --test {spec}], got["spec_command"]
  end

  def test_orca_checks_when_on_path
    put("orca-plugin.json", content: "{}")
    put("tests/w.test.mjs", content: SDK)
    got = detect(fake_orca)
    assert_equal [%w[orca plugin validate .], %w[orca plugin test . --json]], got["checks"]
    refute got.key?("spec_command")
  end

  def test_plain_node_fallback
    put("orca-plugin.json", content: "{}")
    put("tests/w.test.mjs", content: PLAIN)
    got = detect
    assert_equal [%w[node --test]], got["checks"]
    assert_equal %w[node --test {spec}], got["spec_command"]
  end

  def test_sdk_tests_without_orca_yield_nothing
    put("orca-plugin.json", content: "{}")
    put("tests/w.test.mjs", content: SDK)
    got = detect
    assert_equal [], got["checks"]
    refute got.key?("spec_command")
  end
end

class InitNodeEsmDetectorTest < Minitest::Test
  attr_accessor :dir

  def setup = self.dir = Dir.mktmpdir("node-esm")
  def teardown = FileUtils.remove_entry(dir)

  def put(rel, exec: false)
    full = File.join(dir, rel)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, "")
    File.chmod(0o755, full) if exec
  end

  def detect = Giraffe::Init::NodeEsmDetector.detect(dir)

  def test_tests_and_bin_test
    put("worker.mjs")
    put("tests/worker.test.mjs")
    put("bin/test", exec: true)
    assert_equal ["node", [["bin/test"]], %w[node --test {spec}]], detect.values_at("stack", "checks", "spec_command")
  end

  def test_tests_only_and_mjs_only
    put("src/a.mjs")
    assert_equal({"stack" => "node", "checks" => [], "lint" => []}, detect)
    put("test-a.mjs")
    assert_equal [%w[node --test]], detect["checks"]
  end

  def test_node_modules_mjs_ignored
    put("node_modules/x/a.mjs")
    assert_nil detect
  end

  def test_blockers
    put("a.mjs")
    %w[package.json orca-plugin.json go.mod tests/helper_test.rb tests/x.py].each { |rel| assert_blocked(rel) }
  end

  def assert_blocked(rel)
    put(rel)
    assert_nil detect, rel
    FileUtils.rm_f(File.join(dir, rel))
  end
end
