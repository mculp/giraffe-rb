# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/init_fixture"

class InitGitignoreWarningTest < Minitest::Test
  include InitFixture

  WARN_RULES = [[".giraffe/"], [".giraffe"], ["/.giraffe/"], ["**/.giraffe"], [".giraffe/*"], ["/.giraffe/*"],
                [".giraffe/config.yml"], [".giraffe/", "!.giraffe/config.yml"],
                [".giraffe/config.yml", "# !.giraffe/config.yml"]].freeze
  QUIET_RULES = [[".giraffe/runs/"], [".giraffe/runs"], ["# .giraffe/"], [".giraffe/*", "!.giraffe/config.yml"],
                 [".giraffe/*", "!/.giraffe/config.yml"], []].freeze

  def test_warns_for_rules_that_hide_the_config_in_preview_and_write
    WARN_RULES.each do |rules|
      repo = repo_with_ignore(rules)
      assert_warns(rules: rules, result: Giraffe::Init.new(dir: repo).preview)
      assert_warns(rules: rules, result: Giraffe::Init.new(dir: repo).write)
    end
  end

  def test_stays_quiet_when_config_remains_committable
    QUIET_RULES.each { |rules| assert_equal [], Giraffe::Init.new(dir: repo_with_ignore(rules)).preview["warnings"], rules.inspect }
  end

  def test_missing_gitignore_yields_no_warning_and_creates_none
    repo = create_git_repo("no-ignore", branch: "main")
    assert_equal [], Giraffe::Init.new(dir: repo).write["warnings"]
    refute File.exist?(File.join(repo, ".gitignore"))
  end

  def test_gitignore_is_never_modified
    repo = repo_with_ignore([".giraffe/"])
    before = File.read(File.join(repo, ".gitignore"))
    Giraffe::Init.new(dir: repo).write
    assert_equal before, File.read(File.join(repo, ".gitignore"))
  end

  def test_root_gitignore_with_subdir_prefix_warns_for_monorepo_subdir
    sub = monorepo_subdir("svc/.giraffe/")
    assert_warns(rules: "svc/.giraffe/", result: Giraffe::Init.new(dir: sub).preview)
  end

  def test_root_anchored_pattern_does_not_hide_subdir_config
    sub = monorepo_subdir("/.giraffe/")
    assert_equal [], Giraffe::Init.new(dir: sub).preview["warnings"]
  end

  def test_root_rule_with_interior_slash_does_not_hide_subdir_config
    sub = monorepo_subdir(".giraffe/config.yml")
    assert_equal [], Giraffe::Init.new(dir: sub).preview["warnings"]
  end

  def test_deep_root_rule_still_hides_subdir_config
    sub = monorepo_subdir("**/.giraffe/config.yml")
    assert_warns(rules: "**/.giraffe/config.yml", result: Giraffe::Init.new(dir: sub).preview)
  end

  def test_recursive_rule_naming_the_service_path_hides_subdir_config
    ["**/svc/.giraffe/", "**/svc/.giraffe/*"].each do |rule|
      sub = monorepo_subdir(rule)
      assert_warns(rules: rule, result: Giraffe::Init.new(dir: sub).preview)
    end
  end

  def test_recursive_rule_naming_another_service_path_is_quiet
    sub = monorepo_subdir("**/other/.giraffe/")
    assert_equal [], Giraffe::Init.new(dir: sub).preview["warnings"]
  end

  def test_later_directory_negation_reincludes_service_config
    sub = monorepo_subdir("**/svc/.giraffe/\n!/svc/.giraffe/")
    assert_equal [], Giraffe::Init.new(dir: sub).preview["warnings"]
  end

  def test_config_negation_after_directory_exclusion_still_warns
    sub = monorepo_subdir("**/svc/.giraffe/\n!/svc/.giraffe/config.yml")
    assert_warns(rules: "dir then file negation", result: Giraffe::Init.new(dir: sub).preview)
  end

  def test_service_negation_overrides_root_file_rule
    sub = monorepo_subdir("svc/.giraffe/*")
    File.write(File.join(sub, ".gitignore"), "/.giraffe/*\n!/.giraffe/config.yml\n")
    assert_equal [], Giraffe::Init.new(dir: sub).preview["warnings"]
  end

  def test_service_negation_cannot_override_root_directory_rule
    sub = monorepo_subdir("svc/.giraffe/")
    File.write(File.join(sub, ".gitignore"), "!/.giraffe/config.yml\n")
    assert_warns(rules: "root dir rule", result: Giraffe::Init.new(dir: sub).preview)
  end

  private

  def monorepo_subdir(rule)
    repo = create_git_repo("mono-#{rule.hash.abs}", branch: "main")
    File.write(File.join(repo, ".gitignore"), "#{rule}\n")
    FileUtils.mkdir_p(File.join(repo, "svc")).first
  end

  def repo_with_ignore(rules)
    repo = create_git_repo("ignore-#{rules.hash.abs}", branch: "main")
    File.write(File.join(repo, ".gitignore"), rules.map { |rule| "#{rule}\n" }.join) if rules.any?
    repo
  end

  def assert_warns(rules:, result:)
    assert_equal 1, result["warnings"].size, rules.inspect
    assert_includes result["warnings"].first, ".giraffe/runs/"
  end
end

class InitFormatterWarningsTest < Minitest::Test
  include InitFixture

  def test_formatted_output_lists_warnings_and_omits_section_when_clean
    text = formatted(".giraffe/\n")
    assert_match(/Warnings:/, text)
    assert_includes text, ".giraffe/runs/"
    refute_match(/Warnings/, formatted(".giraffe/runs/\n"))
  end

  private

  def formatted(content) = Giraffe::Init::Formatter.format(Giraffe::Init.new(dir: repo_with_ignore(content)).preview)

  def repo_with_ignore(content)
    repo = create_git_repo("fmt-#{content.hash.abs}", branch: "main")
    File.write(File.join(repo, ".gitignore"), content)
    repo
  end
end

class InitOrcaPluginDetectionTest < Minitest::Test
  include InitFixture

  PLAIN = "import test from 'node:test'\n"
  SDK = "import { run } from \"orca/testing\"\n"

  def test_plugin_with_bin_test_and_ruby_helper_is_orca_plugin_not_ruby
    repo = plugin_repo(tests: PLAIN, bin_test: true)
    write_file(repo, rel: "tests/panel_test.rb", content: "# helper\n")
    assert_equal ["orca_plugin", [["bin/test"]], %w[node --test {spec}]], detect(repo)
  end

  def test_init_write_then_doctor_succeeds_for_plugin
    repo = plugin_repo(tests: PLAIN, bin_test: true)
    write_file(repo, rel: "tests/panel_test.rb", content: "# helper\n")
    out, err, st = run_cli("init", "--dir", repo, "--write", "--json")
    assert st.success?, err
    assert_equal ["orca_plugin", true], JSON.parse(out).then { |r| [r.dig("detected", "stack"), r.dig("doctor", "ok")] }
  end

  def test_orca_on_path_yields_validate_and_test_checks
    repo = plugin_repo(tests: PLAIN)
    assert_equal ["orca_plugin", ORCA, %w[node --test {spec}]], detect(repo, path: stub_bins("orca"))
  end

  def test_orca_on_path_with_sdk_tests_omits_spec_command
    repo = plugin_repo(tests: SDK)
    assert_equal ["orca_plugin", ORCA, nil], detect(repo, path: stub_bins("orca"))
  end

  def test_without_orca_plain_tests_use_node_test
    assert_equal ["orca_plugin", [%w[node --test]], %w[node --test {spec}]], detect(plugin_repo(tests: PLAIN))
  end

  def test_without_orca_sdk_tests_yield_no_checks_and_no_spec_command
    result = Giraffe::Init::StackDetector.detect_commands(plugin_repo(tests: SDK), env: {"PATH" => ""})
    assert_equal [[], false], [result["checks"], result.key?("spec_command") && !result["spec_command"].nil?]
  end

  ORCA = [%w[orca plugin validate .], %w[orca plugin test . --json]].freeze

  private

  def plugin_repo(tests:, bin_test: false)
    repo = create_git_repo("plugin-#{tests.hash.abs}-#{bin_test}", branch: "main")
    write_files(repo, files: {"orca-plugin.json" => "{}\n", "worker.mjs" => "export default 1\n",
                              "tests/worker.test.mjs" => tests})
    write_file(repo, rel: "bin/test", content: "#!/bin/sh\nexit 0\n", executable: true) if bin_test
    repo
  end

  def detect(repo, path: "")
    Giraffe::Init::StackDetector.detect_commands(repo, env: {"PATH" => path}).values_at("stack", "checks", "spec_command")
  end
end

class InitPackagelessNodeDetectionTest < Minitest::Test
  include InitFixture

  PLAIN = "import test from 'node:test'\n"
  NODE = ["node", [%w[node --test]], %w[node --test {spec}]].freeze

  def test_esm_repo_without_package_json_is_node_with_and_without_bin_test
    repo = esm_repo("esm-plain")
    assert_equal NODE, detect(repo)
    write_file(repo, rel: "bin/test", content: "#!/bin/sh\nexit 0\n", executable: true)
    assert_equal ["node", [["bin/test"]], %w[node --test {spec}]], detect(repo)
  end

  def test_colocated_tests_alone_are_found
    repo = create_git_repo("colocated", branch: "main")
    write_file(repo, rel: "src/worker.test.mjs", content: PLAIN)
    assert_equal NODE, detect(repo)
  end

  def test_default_node_runner_names_are_found
    %w[test/worker.mjs test-worker.mjs worker-test.mjs worker_test.mjs test.mjs].each do |rel|
      repo = create_git_repo("default-#{rel.hash.abs}", branch: "main")
      write_file(repo, rel: rel, content: PLAIN)
      assert_equal NODE, detect(repo), rel
    end
  end

  def test_orca_plugin_fallback_finds_default_runner_names_and_sdk_imports
    repo = create_git_repo("orca-default", branch: "main")
    write_files(repo, files: {"orca-plugin.json" => "{}\n", "test/worker.mjs" => "import { t } from \"orca/testing\"\n"})
    assert_equal ["orca_plugin", [], nil], detect(repo)
    write_file(repo, rel: "test/worker.mjs", content: PLAIN)
    assert_equal ["orca_plugin", [%w[node --test]], %w[node --test {spec}]], detect(repo)
  end

  def test_tests_only_under_node_modules_or_git_do_not_count
    repo = create_git_repo("ignored-dirs", branch: "main")
    write_file(repo, rel: "node_modules/pkg/a.test.mjs", content: PLAIN)
    write_file(repo, rel: ".git/hooks/b.test.mjs", content: PLAIN)
    refute_equal "node", detect(repo).first
    assert_nil detect(repo).last
  end

  def test_bare_bin_test_with_readme_stays_ruby
    repo = create_git_repo("bare", branch: "main")
    write_file(repo, rel: "bin/test", content: "#!/bin/sh\nexit 0\n", executable: true)
    write_file(repo, rel: "README.md", content: "# x\n")
    assert_equal "ruby", detect(repo).first
  end

  def test_ruby_markers_beat_node_files
    repo = esm_repo("ruby-wins")
    write_file(repo, rel: "Gemfile", content: "source 'https://rubygems.org'\n")
    assert_equal "ruby", detect(repo).first
  end

  def test_package_json_node_repo_keeps_existing_detection
    repo = esm_repo("pkg")
    write_file(repo, rel: "package.json", content: "{\"scripts\":{\"test\":\"vitest run\"}}\n")
    assert_equal "node", detect(repo).first
    assert_equal [%w[npm test]], detect(repo)[1]
  end

  def test_python_go_rust_with_stray_module_file_keep_stack
    {"python" => "pyproject.toml", "go" => "go.mod", "rust" => "Cargo.toml"}.each do |stack, marker|
      repo = create_git_repo("lang-#{stack}", branch: "main")
      write_files(repo, files: {marker => "x\n", "stray.mjs" => "export default 1\n"})
      assert_equal stack, detect(repo).first, marker
    end
  end

  private

  def esm_repo(name)
    repo = create_git_repo(name, branch: "main")
    write_files(repo, files: %w[worker.mjs src/worker.mjs].to_h { |f| [f, "export default 1\n"] }
      .merge("tests/worker.test.mjs" => PLAIN, "src/worker.test.mjs" => PLAIN))
    repo
  end

  def detect(repo)
    Giraffe::Init::StackDetector.detect_commands(repo, env: {"PATH" => ""}).values_at("stack", "checks", "spec_command")
  end
end
