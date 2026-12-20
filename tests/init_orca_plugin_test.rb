# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require_relative "../lib/giraffe/init/orca_plugin_detector"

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
