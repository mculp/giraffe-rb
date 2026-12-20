# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/init_fixture"

# Shared helpers for building repositories and running detection.
module InitOrcaHelpers
  PLAIN = "import test from 'node:test'\n"
  SDK = "import { test } from \"orca/testing\"\n"
  NODE_TEST = %w[node --test {spec}].freeze

  private

  def detect(repo, path: "")
    Giraffe::Init::StackDetector.detect_commands(repo, env: {"PATH" => path})
  end

  def summary(got) = got.values_at("stack", "checks", "spec_command")

  def plugin_repo(name, tests: {"tests/worker.test.mjs" => PLAIN}, bin_test: false, extra: {})
    repo = create_git_repo(name)
    write_files(repo, files: {"orca-plugin.json" => "{}", "worker.mjs" => "export default 1\n"}.merge(tests).merge(extra))
    write_file(repo, rel: "bin/test", content: "#!/bin/sh\nexit 0\n", executable: true) if bin_test
    repo
  end

  def esm_repo(name, files:, bin_test: false)
    repo = create_git_repo(name)
    write_files(repo, files: files)
    write_file(repo, rel: "bin/test", content: "#!/bin/sh\nexit 0\n", executable: true) if bin_test
    repo
  end
end

class InitOrcaPluginDetectionTest < Minitest::Test
  include InitFixture
  include InitOrcaHelpers

  ORCA_CHECKS = [%w[orca plugin validate .], %w[orca plugin test . --json]].freeze

  def test_bin_test_and_ruby_helper_still_detect_orca_plugin
    repo = plugin_repo("full", bin_test: true, extra: {"tests/panel_test.rb" => "# helper\n"})
    assert_equal ["orca_plugin", [["bin/test"]], NODE_TEST], summary(detect(repo))
    assert_equal [], detect(repo)["lint"]
  end

  def test_init_write_and_doctor_succeed_for_plugin_with_bin_test
    repo = plugin_repo("cli", bin_test: true, extra: {"tests/panel_test.rb" => "# helper\n"})
    out, err, status = run_cli("init", "--dir", repo, "--write", "--json")
    assert status.success?, err
    assert_equal ["orca_plugin", true], JSON.parse(out).then { |r| [r.dig("detected", "stack"), r.dig("doctor", "ok")] }
    assert run_cli("doctor", "--config", File.join(repo, ".giraffe", "config.yml"))[2].success?
  end

  def test_orca_on_path_without_bin_test_uses_orca_checks
    repo = plugin_repo("orca-path")
    got = detect(repo, path: stub_bins("orca"))
    assert_equal ["orca_plugin", ORCA_CHECKS, NODE_TEST], summary(got)
  end

  def test_orca_absent_with_plain_tests_falls_back_to_node
    got = detect(plugin_repo("plain"))
    assert_equal ["orca_plugin", [%w[node --test]], NODE_TEST], summary(got)
  end

  def test_orca_absent_with_sdk_tests_has_no_checks_or_spec_command
    got = detect(plugin_repo("sdk-absent", tests: {"tests/worker.test.mjs" => SDK}))
    assert_equal ["orca_plugin", [], nil], summary(got)
  end

  def test_orca_on_path_with_sdk_tests_has_orca_checks_and_no_spec_command
    repo = plugin_repo("sdk-path", tests: {"tests/worker.test.mjs" => SDK})
    assert_equal ["orca_plugin", ORCA_CHECKS, nil], summary(detect(repo, path: stub_bins("orca")))
  end

  def test_mixed_sdk_and_plain_tests_never_get_plain_spec_command
    repo = plugin_repo("mixed", tests: {"tests/a.test.mjs" => PLAIN, "tests/b.test.mjs" => SDK})
    assert_equal ["orca_plugin", [], nil], summary(detect(repo))
  end
end

class InitNodeEsmDetectionTest < Minitest::Test
  include InitFixture
  include InitOrcaHelpers

  LAYOUTS = {
    "root-tests" => {"worker.mjs" => "", "tests/worker.test.mjs" => PLAIN},
    "colocated" => {"src/worker.mjs" => "", "src/worker.test.mjs" => PLAIN},
    "test-dir" => {"worker.mjs" => "", "test/worker.mjs" => PLAIN},
    "dash-prefix" => {"worker.mjs" => "", "test-worker.mjs" => PLAIN}
  }.freeze

  def test_layouts_without_bin_test_run_node_test
    LAYOUTS.each do |name, files|
      assert_equal ["node", [%w[node --test]], NODE_TEST], summary(detect(esm_repo(name, files: files))), name
    end
  end

  def test_layouts_with_bin_test_prefer_it_and_keep_spec_command
    LAYOUTS.each do |name, files|
      repo = esm_repo("#{name}-bin", files: files, bin_test: true)
      assert_equal ["node", [["bin/test"]], NODE_TEST], summary(detect(repo)), name
    end
  end

  def test_mjs_only_repo_has_no_checks_or_spec_command
    got = detect(esm_repo("mjs-only", files: {"worker.mjs" => ""}))
    assert_equal ["node", [], nil], summary(got)
  end

  def test_node_modules_files_are_ignored
    got = detect(esm_repo("vendored", files: {"node_modules/x/a.test.mjs" => PLAIN}, bin_test: true))
    assert_equal ["ruby", [["bin/test"]]], got.values_at("stack", "checks")
  end
end

class InitStackPreservationTest < Minitest::Test
  include InitFixture
  include InitOrcaHelpers

  def test_ruby_repos_keep_their_detection
    rails = esm_repo("rails", files: {"Gemfile" => "gem 'rails'\n", "test/a_test.rb" => ""})
    write_file(rails, rel: "bin/rails", content: "#!/bin/sh\n", executable: true)
    assert_equal ["rails", [["bin/rails", "test"]], ["bin/rails", "test", "{spec}:{line}"]], summary(detect(rails))
    gem = esm_repo("gem", files: {"x.gemspec" => "", "tests/a_test.rb" => ""})
    assert_equal "ruby", detect(gem)["stack"]
  end

  def test_bare_bin_test_and_readme_stay_ruby
    repo = esm_repo("bare", files: {"README.md" => "# x\n"}, bin_test: true)
    assert_equal ["ruby", [["bin/test"]]], detect(repo).values_at("stack", "checks")
  end

  def test_package_json_node_repos_keep_their_detection
    files = {"package.json" => JSON.generate("scripts" => {"test" => "node --test"}), "worker.mjs" => "", "tests/a.test.mjs" => PLAIN}
    repo = esm_repo("pkg", files: files)
    assert_equal ["node", [%w[node --test]], NODE_TEST], summary(detect(repo))
  end

  def test_python_go_and_rust_ignore_a_stray_mjs_file
    assert_equal "python", detect(esm_repo("py", files: {"pyproject.toml" => "", "stray.mjs" => ""}))["stack"]
    assert_equal [%w[go test ./...]], detect(esm_repo("go", files: {"go.mod" => "module x\n", "stray.mjs" => ""}))["checks"]
    assert_equal [%w[cargo test]], detect(esm_repo("rs", files: {"Cargo.toml" => "[package]\n", "stray.mjs" => ""}))["checks"]
  end
end

# Repository and CLI helpers for the gitignore warning tests.
module InitGitignoreHelpers
  private

  def global_ignore_env
    home = File.join(tmp, "home")
    ignore = write_file(home, rel: ".config/git/ignore", content: ".giraffe/\n")
    write_file(home, rel: ".gitconfig", content: "[core]\n\texcludesFile = #{ignore}\n")
    {"HOME" => home, "XDG_CONFIG_HOME" => File.join(home, ".config"), "GIT_CONFIG_GLOBAL" => File.join(home, ".gitconfig")}
  end

  def ruby_repo(name, rules: nil, root: nil)
    repo = root || create_git_repo(name)
    write_file(repo, rel: "bin/test", content: "#!/bin/sh\nexit 0\n", executable: true)
    write_file(repo, rel: ".gitignore", content: rules) if rules
    repo
  end

  def monorepo(name, root_rules:, service_rules: nil)
    repo = create_git_repo(name)
    write_file(repo, rel: ".gitignore", content: root_rules)
    ruby_repo(name, rules: service_rules, root: File.join(repo, "svc"))
    repo
  end

  def json_for(dir, *flags, env: {})
    out, err, status = run_cli("init", "--dir", dir, "--json", *flags, env: env)
    assert status.success?, err
    JSON.parse(out)
  end

  def gitignore_bytes(repo) = Dir.glob(File.join(repo, "**", ".gitignore"), File::FNM_DOTMATCH).sort.to_h { |f| [f, File.binread(f)] }

  def assert_warns_at(repo, dir:, name:)
    before = gitignore_bytes(repo)
    [json_for(dir), json_for(dir, "--write")].each { |result| assert_warning(result["warnings"], name: name) }
    assert_includes run_cli("init", "--dir", dir)[0], "Warnings:", name
    assert_equal before, gitignore_bytes(repo), name
  end
end

class InitGitignoreWarningTest < Minitest::Test
  include InitFixture
  include InitGitignoreHelpers

  WARN_CASES = {
    "dir-slash" => ".giraffe/\n",
    "bare-name" => ".giraffe\n",
    "rooted" => "/.giraffe/\n",
    "star" => ".giraffe/*\n",
    "config-direct" => ".giraffe/config.yml\n",
    "ineffective-reinclude" => ".giraffe/\n!.giraffe/config.yml\n"
  }.freeze
  QUIET_CASES = {
    "runs-only" => ".giraffe/runs/\n",
    "star-reinclude-file" => ".giraffe/*\n!.giraffe/config.yml\n",
    "dir-reinclude-dir" => ".giraffe/\n!.giraffe/\n",
    "comment" => "# .giraffe/\n",
    "missing" => nil
  }.freeze

  def test_warns_in_preview_and_write_without_touching_gitignore
    WARN_CASES.each { |name, rules| assert_warns(name, rules: rules) }
  end

  def test_monorepo_with_ignored_ancestor_warns
    repo = monorepo("mono-warn", root_rules: "svc/\nsvc/.giraffe/\n!svc/.giraffe/\n")
    assert_warns_at(repo, dir: File.join(repo, "svc"), name: "mono-warn")
  end

  def test_quiet_cases_emit_no_warning
    QUIET_CASES.each { |name, rules| assert_quiet(name, rules: rules) }
  end

  def test_monorepo_layered_reinclude_is_quiet
    repo = monorepo("mono-quiet", root_rules: "svc/.giraffe/*\n", service_rules: "!.giraffe/config.yml\n")
    assert_quiet_at(repo, dir: File.join(repo, "svc"), name: "mono-quiet")
  end

  def test_non_git_directory_writes_without_warning
    dir = File.join(tmp, "plain")
    write_file(dir, rel: ".gitignore", content: ".giraffe/\n")
    assert_empty Giraffe::Init::GitignoreWarning.for(dir: dir, config_path: "#{dir}/.giraffe/config.yml", git_root: nil)
    assert_empty json_for(dir, "--write")["warnings"]
    assert_path_exists File.join(dir, ".giraffe", "config.yml")
  end

  def test_global_excludes_file_does_not_warn
    env = global_ignore_env
    assert_equal [], json_for(ruby_repo("global-ignore"), "--write", env: env)["warnings"]
  end

  def test_formatted_output_has_warnings_section_only_when_warned
    out, = run_cli("init", "--dir", ruby_repo("fmt-warn", rules: ".giraffe/\n"))
    assert_includes out, "Warnings:"
    section = out.split("Warnings:", 2).last.split("\n\n").first
    assert_includes section, "Narrow .gitignore to '.giraffe/runs/'"
  end

  def test_formatted_output_has_no_warnings_section_when_quiet
    quiet_out, = run_cli("init", "--dir", ruby_repo("fmt-quiet", rules: ".giraffe/runs/\n"))
    refute_includes quiet_out, "Warnings:"
  end

  private

  def assert_warns(name, rules:)
    repo = ruby_repo(name, rules: rules)
    assert_warns_at(repo, dir: repo, name: name)
  end

  def assert_quiet(name, rules:)
    repo = ruby_repo(name, rules: rules)
    assert_quiet_at(repo, dir: repo, name: name)
  end

  def assert_warning(warnings, name:)
    assert_equal 1, warnings.size, name
    assert_includes warnings.first, ".gitignore", name
    assert_includes warnings.first, ".giraffe/runs/", name
  end

  def assert_quiet_at(repo, dir:, name:)
    before = gitignore_bytes(repo)
    assert_equal [[], []], [json_for(dir)["warnings"], json_for(dir, "--write")["warnings"]], name
    refute_includes run_cli("init", "--dir", dir)[0], "Warnings:", name
    assert_equal before, gitignore_bytes(repo), name
  end
end
