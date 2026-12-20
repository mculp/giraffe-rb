# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/init_fixture"

module OrcaInitHelpers
  NODE_SPEC = ["node", "--test", "{spec}"].freeze

  private

  def assert_cli_success(*args)
    _out, err, status = run_cli(*args)
    assert status.success?, err
  end

  def detect(dir, path: "")
    Giraffe::Init::StackDetector.new(dir, env: {"PATH" => path}).commands
  end

  def orca_repo(name, bin_test: false, helper: false)
    repo = create_git_repo(name)
    write_files(repo, files: {"orca-plugin.json" => "{}\n", "worker.mjs" => "export {}\n", "tests/worker.test.mjs" => ""})
    write_file(repo, rel: "tests/panel_test.rb", content: "# helper\n") if helper
    write_file(repo, rel: "bin/test", content: "#!/bin/sh\nexit 0\n", executable: true) if bin_test
    repo
  end

  def esm_repo(name, bin_test: false)
    repo = create_git_repo(name)
    write_files(repo, files: {"worker.mjs" => "export {}\n", "tests/worker.test.mjs" => ""})
    write_file(repo, rel: "bin/test", content: "#!/bin/sh\nexit 0\n", executable: true) if bin_test
    repo
  end
end

class InitOrcaPluginDetectionTest < Minitest::Test
  include InitFixture
  include OrcaInitHelpers

  def test_orca_repo_with_bin_test_and_ruby_helper_is_orca_plugin_not_ruby
    repo = orca_repo("orca-full", bin_test: true, helper: true)
    assert_equal ["orca_plugin", [["bin/test"]], [], NODE_SPEC],
                 detect(repo).values_at("stack", "checks", "lint", "spec_command")
  end

  def test_cli_init_write_and_doctor_succeed_on_orca_repo
    repo = orca_repo("orca-cli", bin_test: true, helper: true)
    config = File.join(repo, ".giraffe", "config.yml")
    assert_cli_success("init", "--write", "--dir", repo)
    assert_cli_success("doctor", "--config", config)
  end

  def test_orca_checks_use_orca_commands_when_orca_is_on_path
    repo = orca_repo("orca-stub")
    checks = detect(repo, path: stub_bins("orca"))["checks"]
    assert_equal [%w[orca plugin validate .], %w[orca plugin test . --json]], checks
  end

  def test_orca_checks_fall_back_to_node_test_without_orca
    repo = orca_repo("orca-nopath")
    assert_equal [%w[node --test]], detect(repo, path: File.join(tmp, "empty"))["checks"]
  end

  def test_orca_repo_without_tests_or_orca_has_no_checks_or_spec_command
    repo = create_git_repo("orca-bare")
    write_file(repo, rel: "orca-plugin.json", content: "{}\n")
    result = detect(repo, path: File.join(tmp, "empty"))
    assert_equal ["orca_plugin", [], [], nil], result.values_at("stack", "checks", "lint", "spec_command")
  end

  def test_package_json_less_node_repo_with_and_without_bin_test
    with = detect(esm_repo("esm-bin", bin_test: true))
    without = detect(esm_repo("esm-plain"))
    assert_equal ["node", [["bin/test"]], [], NODE_SPEC], with.values_at("stack", "checks", "lint", "spec_command")
    assert_equal ["node", [%w[node --test]], [], NODE_SPEC], without.values_at("stack", "checks", "lint", "spec_command")
  end

  def test_other_language_markers_keep_their_stack_despite_node_files
    {"go.mod" => "go", "Cargo.toml" => "rust", "pyproject.toml" => "python"}.each do |marker, stack|
      repo = esm_repo("other-#{stack}")
      write_file(repo, rel: marker, content: "x\n")
      assert_equal stack, detect(repo)["stack"]
    end
  end
end

class InitStackPreservationTest < Minitest::Test
  include InitFixture
  include OrcaInitHelpers

  def test_bare_bin_test_and_readme_stays_ruby
    repo = create_git_repo("bare-ruby")
    write_file(repo, rel: "README.md", content: "# x\n")
    write_file(repo, rel: "bin/test", content: "#!/bin/sh\n", executable: true)
    assert_equal ["ruby", [["bin/test"]]], detect(repo).values_at("stack", "checks")
  end

  def test_rails_minitest_repo_stays_ruby
    repo = create_git_repo("rails-app")
    write_files(repo, files: {"Gemfile" => "gem 'rails'\n", "test/a_test.rb" => "# t\n"})
    write_file(repo, rel: "bin/rails", content: "#!/bin/sh\n", executable: true)
    assert_equal ["rails", [["bin/rails", "test"]]], detect(repo).values_at("stack", "checks")
  end

  def test_gemfile_keeps_mjs_repo_ruby
    repo = esm_repo("rubyish")
    write_file(repo, rel: "Gemfile", content: "source 'https://rubygems.org'\n")
    assert_equal "ruby", detect(repo)["stack"]
  end

  def test_package_json_node_repo_is_detected_as_before
    repo = create_git_repo("pkg-node")
    write_files(repo, files: {"yarn.lock" => "", "worker.mjs" => "", "package.json" => JSON.generate("scripts" => {"test" => "jest"})})
    assert_equal ["node", [%w[yarn test]], %w[yarn jest {spec}]], detect(repo).values_at("stack", "checks", "spec_command")
  end
end

class InitGitignoreWarningTest < Minitest::Test
  include InitFixture

  WARN = [".giraffe/", ".giraffe", "/.giraffe/", ".giraffe/*", ".giraffe/config.yml"].freeze
  QUIET = [".giraffe/runs/\n", ".giraffe/runs\n", ".giraffe/\n!.giraffe/config.yml\n", "# .giraffe/\n", nil].freeze

  def test_hiding_patterns_warn_in_preview_write_and_formatted_output
    WARN.each_with_index { |pattern, index| assert_pattern_warns(name: "warn-#{index}", content: "#{pattern}\n") }
  end

  def test_non_hiding_gitignores_give_no_warnings
    QUIET.each_with_index { |content, index| assert_pattern_quiet(name: "quiet-#{index}", content: content) }
  end

  def test_git_root_gitignore_is_inspected_for_a_subdirectory
    repo = ignored_repo(name: "monorepo-warn", content: "/app/.giraffe/\n")
    sub = File.join(repo, "app")
    FileUtils.mkdir_p(sub)
    assert_warns(Giraffe::Init.new(dir: sub).preview)
    assert_equal "/app/.giraffe/\n", File.read(File.join(repo, ".gitignore"))
  end

  def test_git_root_gitignore_for_another_subdirectory_is_quiet
    repo = ignored_repo(name: "monorepo-quiet", content: "/other/.giraffe/\n")
    sub = File.join(repo, "app")
    FileUtils.mkdir_p(sub)
    assert_quiet(Giraffe::Init.new(dir: sub).preview)
  end

  private

  def ignored_repo(name:, content:)
    repo = create_git_repo(name)
    write_file(repo, rel: ".gitignore", content: content) if content
    repo
  end

  def assert_pattern_warns(name:, content:)
    repo = ignored_repo(name: name, content: content)
    assert_warns(Giraffe::Init.new(dir: repo).preview)
    assert_warns(Giraffe::Init.new(dir: repo).write)
    assert_unchanged(repo: repo, content: content)
  end

  def assert_pattern_quiet(name:, content:)
    repo = ignored_repo(name: name, content: content)
    assert_quiet(Giraffe::Init.new(dir: repo).preview)
    assert_quiet(Giraffe::Init.new(dir: repo).write)
    assert_unchanged(repo: repo, content: content)
  end

  def assert_warns(result)
    assert_equal 1, result["warnings"].size
    assert_includes result["warnings"].first, ".giraffe/runs/"
    text = Giraffe::Init::Formatter.format(result)
    assert_includes text, "Warnings:"
    assert_includes text, ".giraffe/runs/"
  end

  def assert_quiet(result)
    assert_equal [], result["warnings"]
    refute_includes Giraffe::Init::Formatter.format(result), "Warnings:"
  end

  def assert_unchanged(repo:, content:)
    path = File.join(repo, ".gitignore")
    return refute(File.exist?(path)) unless content

    assert_equal content, File.read(path)
  end
end
