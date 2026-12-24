# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/init_fixture"

# Verifies labeled workflow_checks, commented scaffolding, and Config.load compatibility.
class InitWorkflowChecksScaffoldingTest < Minitest::Test
  include InitFixture

  STACK_LABELS = {
    "ruby_sandi" => [{"checks" => [["bin/test"]], "lint" => [["bundle", "exec", "sandi"]]}, {"Test suite" => ["bin/test"], "Sandi" => ["bundle", "exec", "sandi"]}],
    "ruby_rspec" => [{"checks" => [["bundle", "exec", "rspec"]], "lint" => [["bundle", "exec", "rubocop"]]}, {"RSpec" => ["bundle", "exec", "rspec"], "RuboCop" => ["bundle", "exec", "rubocop"]}],
    "node_npm" => [{"checks" => [["npm", "test"]], "lint" => [["npm", "run", "lint"], ["npm", "run", "typecheck"]]}, {"Test suite" => ["npm", "test"], "Lint" => ["npm", "run", "lint"], "Typecheck" => ["npm", "run", "typecheck"]}],
    "python_uv" => [{"checks" => [%w[uv run pytest]], "lint" => [%w[uv run ruff check]]}, {"Pytest" => %w[uv run pytest], "Ruff check" => %w[uv run ruff check]}],
    "go" => [{"checks" => [%w[go test ./...]], "lint" => []}, {"Go test" => %w[go test ./...]}],
    "rust" => [{"checks" => [%w[cargo test]], "lint" => []}, {"Cargo test" => %w[cargo test]}],
    "orca_cli" => [{"checks" => [%w[orca plugin validate .], %w[orca plugin test . --json]], "lint" => []},
                   {"Orca plugin validate" => %w[orca plugin validate .], "Orca plugin test" => %w[orca plugin test . --json]}]
  }.freeze

  def test_emits_valid_human_friendly_workflow_checks_across_stacks
    STACK_LABELS.each { |name, (detected, expected)| assert_stack_labels(name, detected: detected, expected: expected) }
  end

  def test_labeler_deduplicates_collisions_and_avoids_check_n_names
    detected = {"checks" => [["./scripts/Check 1"], ["bin/test"], ["ruby", "-Itest", "-e", "1"], ["ruby", "-Itests", "-e", "1"]], "lint" => [["bin/test"]]}
    labels = Giraffe::Init::CheckLabeler.labels_for(detected)
    assert_equal ["Run Check 1", "Test suite", "Minitest", "Minitest 2"], labels.keys
    labels.each { |key, value| assert Giraffe::Workflows::Settings.check?(key: key, value: value), key }
  end

  def test_commented_scaffolding_renders_for_github_repos_and_validates_when_uncommented
    repo = create_git_repo("scaffold-app", branch: "main", remote: "git@github.com:acme/scaffold.git")
    write_file(repo, rel: "bin/test", content: "#!/bin/sh\nexit 0\n", executable: true)
    assert_scaffolding_comments_valid(repo)
    assert_local_repo_omits_scaffolding
  end

  private

  def assert_stack_labels(name, detected:, expected:)
    yaml = Giraffe::Init::YamlRenderer.render(detected.merge("base" => "main", "pr_base" => "main", "runner" => "claude"))
    parsed = YAML.safe_load(yaml, aliases: false)
    assert_equal expected, parsed["workflow_checks"], name
    parsed["workflow_checks"].each { |key, value| assert Giraffe::Workflows::Settings.check?(key: key, value: value), "#{name}: #{key}" }
  end

  def assert_scaffolding_comments_valid(repo)
    yaml = Giraffe::Init.new(dir: repo, env: {"PATH" => ENV.fetch("PATH")}).preview.fetch("yaml")
    assert_config_loads_and_preserves_defaults(repo, yaml: yaml)
    assert_uncommented_scaffolding_loads(repo, yaml: yaml)
  end

  def assert_config_loads_and_preserves_defaults(repo, yaml:)
    cfg = Giraffe::Config.load(write_file(repo, rel: ".giraffe/config.yml", content: yaml))
    assert_equal({"Test suite" => ["bin/test"]}, cfg.data["workflow_checks"])
    assert_nil cfg.data["bot_reviewers"]
    assert_nil cfg.data["workflow_tools"]
  end

  def assert_uncommented_scaffolding_loads(repo, yaml:)
    active = yaml.gsub(/^# ((?:bot_reviewers|bot_review_timeout|bot_review_timeout_action|workflow_tools):|  )/, '\1')
    cfg = Giraffe::Config.load(write_file(repo, rel: ".giraffe/uncommented.yml", content: active))
    assert_equal ["review-bot[bot]"], cfg.data["bot_reviewers"]
    assert_equal "1", cfg.data.dig("workflow_tools", "example-check", "version")
  end

  def assert_local_repo_omits_scaffolding
    local = create_git_repo("local-scaffold")
    yaml = Giraffe::Init.new(dir: local, env: {"PATH" => ENV.fetch("PATH")}).preview.fetch("yaml")
    refute_includes yaml, "bot_reviewers:"
    refute_includes yaml, "workflow_tools:"
  end
end

# Verifies out-of-tree runs_dir guidance and warnings for Orca plugin repositories.
class InitOrcaRunsDirTest < Minitest::Test
  include InitFixture

  def test_orca_plugin_sets_relative_out_of_tree_runs_dir_and_warns_without_host_paths
    repo = plugin_repo("My Plugin! App")
    result = Giraffe::Init.new(dir: repo, env: {"PATH" => stub_bins("orca")}).preview
    assert_orca_warning_and_config(repo, result: result, expected: "../../.giraffe-runs/my-plugin-app")
  end

  def test_orca_plugin_custom_output_computes_relative_sibling_path_and_passes_doctor
    repo = plugin_repo("sample-plugin", executable: true)
    result = Giraffe::Init.new(dir: repo, output: "custom.yml", env: {"PATH" => "#{stub_bins('claude', 'gh')}:#{ENV.fetch('PATH')}"}).write
    assert_equal "../.giraffe-runs/sample-plugin", result.dig("detected", "suggested_runs_dir")
    assert result.dig("doctor", "ok"), result.dig("doctor", "checks").inspect
    assert_equal File.join(tmp, ".giraffe-runs", "sample-plugin"), Giraffe::Config.load(result["config_path"]).data["runs_dir"]
  end

  def test_orca_plugin_cli_formatter_reports_out_of_tree_runs_dir
    out, err, status = run_cli("init", "--dir", plugin_repo("fmt-plugin", executable: true))
    assert status.success?, err
    assert_includes out, "../../.giraffe-runs/fmt-plugin"
    assert_match(/^Warnings:/, out)
    refute_includes out, "runs are stored under .giraffe/runs/"
  end

  def test_orca_plugin_unwritable_parent_omits_runs_dir_and_warns
    locked = File.join(tmp, "locked").tap { |dir| FileUtils.mkdir_p(dir) }
    repo = plugin_repo("locked/unwritable-plugin", executable: true)
    assert_unwritable_parent_omits_runs_dir(locked, repo: repo)
  end

  private

  def assert_unwritable_parent_omits_runs_dir(locked, repo:)
    File.chmod(0o555, locked)
    assert_locked_preview(locked, repo: repo)
  ensure
    File.chmod(0o755, locked)
  end

  def assert_locked_preview(locked, repo:)
    result = Giraffe::Init.new(dir: repo, env: {"PATH" => ENV.fetch("PATH")}).preview
    return if File.writable?(locked)
    assert_nil result.dig("detected", "suggested_runs_dir")
    assert_includes result["warnings"].join("\n"), "not writable"
  end

  def plugin_repo(name, executable: false)
    repo = create_git_repo(name)
    write_files(repo, files: {"orca-plugin.json" => "{}\n", "worker.mjs" => "export default 1\n"})
    write_file(repo, rel: "bin/test", content: "#!/bin/sh\nexit 0\n", executable: true) if executable
    repo
  end

  def assert_orca_warning_and_config(repo, result:, expected:)
    assert_equal expected, result.dig("detected", "suggested_runs_dir")
    assert_includes result["warnings"].join("\n"), "50 MB"
    refute_includes [result["warnings"].join("\n"), result["yaml"]].join("\n"), tmp
    cfg = Giraffe::Config.load(write_file(repo, rel: ".giraffe/config.yml", content: result["yaml"]))
    assert_equal File.join(tmp, ".giraffe-runs", "my-plugin-app"), cfg.data["runs_dir"]
  end
end
