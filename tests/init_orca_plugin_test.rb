# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/init_fixture"

# Orca plugin and manifest-less Node detection, plus the .gitignore warning.
class InitOrcaDetectionTest < Minitest::Test
  include InitFixture

  PLAIN = "import test from 'node:test'\nconst label = 'orca'\n"
  SDK_BODIES = ["import { t } from \"orca/testing\"\n", "const t = require('orca/testing')\n",
                "const t = await import(\"orca/testing\")\n", "import 'orca'\n"].freeze
  NODE_TEST = ["node", "--test", "{spec}"].freeze

  def test_orca_plugin_with_bin_test_and_ruby_helper_is_orca_plugin
    repo = plugin_repo("plugin", executable: true)
    write_file(repo, rel: "tests/panel_test.rb", content: "require 'minitest/autorun'\n")
    assert_equal ["orca_plugin", [["bin/test"]], NODE_TEST, []], detect(repo).values_at("stack", "checks", "spec_command", "lint")
  end

  def test_init_write_then_doctor_succeed_for_plugin
    repo = plugin_repo("plugin-cli", executable: true)
    write_file(repo, rel: "tests/panel_test.rb")
    config = File.join(repo, ".giraffe", "config.yml")
    assert_cli_succeeds("init", "--dir", repo, "--write")
    assert_cli_succeeds("doctor", "--config", config)
  end

  def test_plugin_without_bin_test_uses_orca_when_installed
    repo = plugin_repo("plugin-orca")
    found = detect(repo, path: stub_bins("orca"))
    assert_equal [["orca", "plugin", "validate", "."], ["orca", "plugin", "test", ".", "--json"]], found["checks"]
  end

  def test_plugin_without_orca_falls_back_to_node_test
    found = detect(plugin_repo("plugin-node"))
    assert_equal [[["node", "--test"]], NODE_TEST], found.values_at("checks", "spec_command")
  end

  def test_plugin_tests_importing_sdk_have_no_plain_runner
    SDK_BODIES.each_with_index do |body, i|
      found = detect(plugin_repo("plugin-sdk-#{i}", test_body: body))
      assert_equal ["orca_plugin", [], nil], found.values_at("stack", "checks", "spec_command"), body
    end
  end

  def test_sdk_imported_only_by_local_helper_has_no_plain_runner
    repo = plugin_repo("plugin-helper", test_body: "import { h } from './helpers.mjs'\n")
    write_file(repo, rel: "tests/helpers.mjs", content: "import { t } from 'orca/testing'\nexport const h = t\n")
    assert_equal ["orca_plugin", [], nil], detect(repo).values_at("stack", "checks", "spec_command")
  end

  def test_scan_follows_real_imports_not_comment_lookalikes
    bodies = {"glob" => "const g = 'fixtures/*.json'\nawait import('orca/testing')\n/* done */\n",
              "noext" => "const h = require('../bin/test-helper')\n"}
    bodies.each { |name, body| assert_nil detect(sdk_repo(body, name: name))["spec_command"], name }
  end

  def test_type_only_sdk_import_keeps_plain_runner
    body = "import type { PluginContext } from 'orca/testing'\nimport test from 'node:test'\n"
    assert_equal NODE_TEST, detect(plugin_repo("plugin-type", test_body: body))["spec_command"]
  end

  def test_plugin_with_package_test_script_keeps_it_when_no_runner_applies
    repo = plugin_repo("plugin-npm", test_body: SDK_BODIES.first)
    write_file(repo, rel: "package.json", content: "{\"scripts\": {\"test\": \"jest\"}}\n")
    assert_equal [["npm", "test"]], detect(repo)["checks"]
  end

  def test_commented_out_sdk_import_does_not_block_plain_runner
    repo = plugin_repo("plugin-comment", test_body: "// import './helpers.mjs'\n/* import './helpers.mjs' */\n#{PLAIN}")
    write_file(repo, rel: "tests/helpers.mjs", content: "import 'orca/testing'\n")
    assert_equal NODE_TEST, detect(repo)["spec_command"]
  end

  def test_binary_relative_import_does_not_crash_detection
    repo = plugin_repo("plugin-wasm", test_body: "import './engine.wasm'\n#{PLAIN}")
    File.binwrite(File.join(repo, "tests", "engine.wasm"), "\xFF\xFE".b)
    assert_equal NODE_TEST, detect(repo)["spec_command"]
  end

  def test_plain_ruby_repo_still_ruby_with_empty_warnings
    repo = create_git_repo("ruby-plain")
    write_file(repo, rel: "Gemfile", content: "source 'https://rubygems.org'\n")
    write_file(repo, rel: "tests/a_test.rb", content: "")
    result = Giraffe::Init.new(dir: repo, env: {"PATH" => ENV.fetch("PATH")}).preview
    assert_equal ["ruby", []], [result.dig("detected", "stack"), result["warnings"]]
  end

  private

  def sdk_repo(body, name:)
    repo = plugin_repo("plugin-#{name}", test_body: body)
    write_file(repo, rel: "bin/test-helper", content: "require('orca/testing')\n")
    repo
  end

  def plugin_repo(name, executable: nil, test_body: PLAIN)
    repo = create_git_repo(name)
    write_files(repo, files: {"orca-plugin.json" => "{}\n", "worker.mjs" => "export default 1\n", "tests/worker.test.mjs" => test_body})
    add_bin_test(repo) if executable
    repo
  end

  def assert_cli_succeeds(*args)
    _out, err, status = run_cli(*args)
    assert status.success?, err
  end

  def add_bin_test(repo)
    write_file(repo, rel: "bin/test", content: "#!/bin/sh\nexit 0\n", executable: true)
  end

  def detect(repo, path: File.join(tmp, "no-such-bin"))
    Giraffe::Init::StackDetector.new(repo, env: {"PATH" => path}).commands
  end
end

# Node ESM repositories without a package.json.
class InitNodeEsmDetectionTest < Minitest::Test
  include InitFixture

  PLAIN = InitOrcaDetectionTest::PLAIN
  NODE_TEST = InitOrcaDetectionTest::NODE_TEST
  NODE_LAYOUTS = [["root", "worker.mjs", "tests/worker.test.mjs"],
    ["colocated", "src/worker.mjs", "src/worker.test.mjs"],
    ["singular", "worker.mjs", "test/worker.mjs"], ["dashed", "worker.mjs", "test-worker.mjs"]].freeze

  def test_manifest_less_node_esm_layouts_are_node_with_and_without_bin_test
    NODE_LAYOUTS.product([true, false]).each do |(name, source, test), exec|
      assert_node_layout(source, test: test, name: "#{name}-#{exec}", executable: exec)
    end
  end

  def test_helper_in_plural_tests_directory_without_suffix_is_not_a_test
    repo = create_git_repo("node-helper")
    write_files(repo, files: {"tests/worker.mjs" => "export default 1\n"})
    assert_equal ["node", [], nil], detect(repo).values_at("stack", "checks", "spec_command")
  end

  private

  def assert_node_layout(source, test:, name:, executable:)
    repo = create_git_repo(name)
    write_files(repo, files: {source => "export default 1\n", test => PLAIN})
    add_bin_test(repo) if executable
    expected = executable ? [["bin/test"]] : [["node", "--test"]]
    assert_equal ["node", expected, NODE_TEST], detect(repo).values_at("stack", "checks", "spec_command"), name
  end

  def add_bin_test(repo)
    write_file(repo, rel: "bin/test", content: "#!/bin/sh\nexit 0\n", executable: true)
  end

  def detect(repo)
    Giraffe::Init::StackDetector.new(repo, env: {"PATH" => File.join(tmp, "no-such-bin")}).commands
  end
end

# .gitignore warnings for an ignored .giraffe/ directory.
class InitGitignoreWarningTest < Minitest::Test
  include InitFixture

  WARN_RULES = {
    "dir-slash" => [".giraffe/"], "bare" => [".giraffe"], "anchored" => ["/.giraffe/"],
    "star" => [".giraffe/*"], "file" => [".giraffe/config.yml"],
    "ineffective-negation" => [".giraffe/", "!.giraffe/config.yml"]
  }.freeze
  CLEAN_RULES = {
    "runs-only" => [".giraffe/runs/"], "reincluded" => [".giraffe/*", "!.giraffe/config.yml"],
    "dir-reincluded" => [".giraffe/", "!.giraffe/"], "comment" => ["# .giraffe/"]
  }.freeze

  def test_ignored_settings_warn_in_preview_and_write_without_touching_gitignore
    WARN_RULES.each do |name, rules|
      repo = repo_with_ignore(name, rules: rules)
      assert_warns_and_keeps_ignore(repo, pattern: rules.first, name: name)
    end
  end

  def test_terminal_control_characters_in_patterns_are_neutralized
    repo = repo_with_ignore("ctrl", rules: ["[.\e]giraffe/"])
    warnings = preview(repo)["warnings"]
    assert_equal 1, warnings.size
    refute_match(/[[:cntrl:]]/, warnings.first)
    assert_includes warnings.first, "[.?]giraffe/"
  end

  def test_monorepo_ignored_service_directory_warns
    repo = repo_with_ignore("mono", rules: ["svc/", "svc/.giraffe/", "!svc/.giraffe/"], dir: "svc")
    assert_actionable(preview(File.join(repo, "svc"))["warnings"], pattern: "svc/", label: "mono")
  end

  def test_formatted_cli_output_has_warnings_section
    repo = repo_with_ignore("cli", rules: [".giraffe/"])
    out, = run_cli("init", "--dir", repo)
    assert_match(/^Warnings:/, out)
    assert_includes out, ".giraffe/runs/"
    assert_clean_output(repo_with_ignore("cli-clean", rules: [".giraffe/runs/"]))
  end

  def assert_clean_output(repo)
    refute_match(/Warnings/, run_cli("init", "--dir", repo).first)
  end

  def test_safe_rules_give_empty_warnings
    CLEAN_RULES.each do |name, rules|
      assert_equal [], preview(repo_with_ignore(name, rules: rules))["warnings"], name
    end
  end

  def test_monorepo_service_reinclude_gives_empty_warnings
    repo = repo_with_ignore("mono-ok", rules: ["svc/.giraffe/*"], dir: "svc")
    write_file(repo, rel: "svc/.gitignore", content: "!.giraffe/config.yml\n")
    assert_equal [], preview(File.join(repo, "svc"))["warnings"]
  end

  def test_tracked_config_gives_empty_warnings
    repo = repo_with_ignore("tracked", rules: [".giraffe/"])
    write_file(repo, rel: ".giraffe/config.yml", content: "{}\n")
    git_in(repo, "add", "-f", ".giraffe/config.yml")
    git_in(repo, "commit", "-q", "-m", "track")
    assert_equal [], Giraffe::Init.new(dir: repo, env: env).write(force: true)["warnings"]
  end

  def test_missing_gitignore_and_non_git_directory_give_empty_warnings
    assert_equal [], preview(create_git_repo("no-ignore"))["warnings"]
    plain = File.join(tmp, "plain").tap { |dir| FileUtils.mkdir_p(dir) }
    assert_equal [], preview(plain)["warnings"]
  end

  def test_global_excludes_do_not_warn
    repo = create_git_repo("global")
    out, err, status = run_cli("init", "--dir", repo, "--json", env: {"GIT_CONFIG_GLOBAL" => global_config})
    assert status.success?, err
    assert_equal [], JSON.parse(out)["warnings"]
  end

  private

  def global_config
    global = write_file(tmp, rel: "global-ignore", content: ".giraffe\n")
    write_file(tmp, rel: "global-gitconfig", content: "[core]\n\texcludesFile = #{global}\n")
  end

  def env = {"PATH" => ENV.fetch("PATH")}

  def preview(dir) = Giraffe::Init.new(dir: dir, env: env).preview

  def repo_with_ignore(name, rules:, dir: nil)
    repo = create_git_repo(name)
    FileUtils.mkdir_p(File.join(repo, dir)) if dir
    write_file(repo, rel: ".gitignore", content: "#{rules.join("\n")}\n")
    repo
  end

  def assert_warns_and_keeps_ignore(repo, pattern:, name:)
    before = File.binread(File.join(repo, ".gitignore"))
    assert_actionable(preview(repo)["warnings"], pattern: pattern, label: name)
    assert_actionable(Giraffe::Init.new(dir: repo, env: env).write["warnings"], pattern: pattern, label: name)
    assert_equal before, File.binread(File.join(repo, ".gitignore")), name
  end

  def assert_actionable(warnings, pattern:, label:)
    assert_equal 1, warnings.size, label
    assert_includes warnings.first, ".gitignore", label
    assert_includes warnings.first, pattern, label
    assert_includes warnings.first, ".giraffe/runs/", label
  end
end
