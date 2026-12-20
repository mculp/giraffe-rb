# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/init_fixture"

class RepoDefaultsTest < Minitest::Test
  include InitFixture

  def test_empty_config_infers_repo_runs_dir_store_github_and_origin_head
    repo = repo_with_github_origin("ssh-repo", branch: "main", url: "git@github.com:acme/widget.git")
    cfg = Giraffe::Config.load(write_file(repo, rel: ".giraffe/config.yml", content: "{}\n"))
    assert_equal [repo, File.join(repo, ".giraffe", "runs"), "local", "acme/widget", "origin/main", "main"],
                 cfg.data.values_at("repo", "runs_dir", "store", "github_repo", "base", "pr_base")
  end

  def test_https_remote_and_master_branch_and_local_repo_without_github_remote
    https_repo = repo_with_github_origin("https-repo", branch: "master", url: "https://github.com/acme/web.git")
    assert_https_and_local_defaults(https_repo)
  end

  def test_explicit_values_win_and_unknown_keys_or_explicit_empty_checks_stay_rejected
    repo = create_git_repo("explicit-repo", branch: "main", remote: "git@github.com:acme/app.git")
    cfg = Giraffe::Config.load(write_file(repo, rel: ".giraffe/config.yml", content: "base: custom\npr_base: release\ngithub_repo: other/repo\n"))
    assert_equal %w[custom release other/repo], cfg.data.values_at("base", "pr_base", "github_repo")
    assert_invalid_explicit_configs(repo)
  end

  private

  def repo_with_github_origin(name, branch:, url:)
    repo = create_git_repo(name, branch: branch)
    attach_bare_origin(repo, branch: branch)
    git_in(repo, "remote", "set-url", "origin", url)
    repo
  end

  def assert_https_and_local_defaults(https_repo)
    https_cfg = Giraffe::Config.load(write_file(https_repo, rel: ".giraffe/config.yml", content: "{}\n"))
    assert_equal %w[acme/web origin/master master], https_cfg.data.values_at("github_repo", "base", "pr_base")
    local = create_git_repo("local-only", branch: "trunk")
    local_cfg = Giraffe::Config.load(write_file(local, rel: ".giraffe/config.yml", content: "{}\n"))
    assert_equal [nil, "trunk", "trunk", "local"], local_cfg.data.values_at("github_repo", "base", "pr_base", "store")
  end

  def assert_invalid_explicit_configs(repo)
    assert_raises(Giraffe::Error) { Giraffe::Config.load(write_file(repo, rel: ".giraffe/bad-key.yml", content: "modle: sonnet\n")) }
    assert_raises(Giraffe::Error) { Giraffe::Config.load(write_file(repo, rel: ".giraffe/empty-checks.yml", content: "checks: []\n")) }
    assert_raises(Giraffe::Error) { Giraffe::Config.load(write_file(repo, rel: ".giraffe/empty-spec.yml", content: "checks: [[\"true\"]]\nspec_command: []\n")) }
  end
end

class StackDetectorTest < Minitest::Test
  include InitFixture

  NODE_CASES = [
    ["pnpm-app", "pnpm-lock.yaml", "vitest run", ["typescript", [["pnpm", "test"]], ["pnpm", "exec", "vitest", "run", "{spec}"]]],
    ["yarn-app", "yarn.lock", "jest", ["node", [["yarn", "test"]], ["yarn", "jest", "{spec}"]]],
    ["bun-app", "bun.lock", "node --test", ["node", [["node", "--test"]], ["node", "--test", "{spec}"]]]
  ].freeze

  def test_detects_ruby_rails_rspec_minitest_lint_and_ruby_version
    assert_rails_detection
    assert_rspec_and_rubocop_detection
    assert_minitest_and_tool_versions_detection
  end

  def test_detects_node_package_managers_scripts_and_spec_runners
    NODE_CASES.each { |name, lock, cmd, expected| assert_node_stack(name, lock: lock, test_cmd: cmd, expected: expected) }
  end

  def test_detects_python_go_rust_guidance_docs_and_runners
    assert_python_detection
    assert_go_and_rust_detection
    assert_docs_and_runner_detection
  end

  private

  def assert_rails_detection
    repo = create_git_repo("rails-app")
    write_files(repo, files: {"Gemfile" => "gem 'rails'\n", "test/sample_test.rb" => "# test\n"})
    write_file(repo, rel: "bin/rails", content: "#!/bin/sh\n", executable: true)
    assert_equal ["rails", [["bin/rails", "test"]], ["bin/rails", "test", "{spec}:{line}"]],
                 Giraffe::Init::StackDetector.detect_commands(repo).values_at("stack", "checks", "spec_command")
  end

  def assert_rspec_and_rubocop_detection
    repo = create_git_repo("rspec-app")
    write_files(repo, files: {"Gemfile" => "gem 'rspec'\n", "spec/app_spec.rb" => "# spec\n", ".rubocop.yml" => "AllCops: {}\n", ".ruby-version" => "3.4.2\n"})
    detected = Giraffe::Init::StackDetector.detect_commands(repo)
    assert_equal ["ruby", [["bundle", "exec", "rspec"]], [["bundle", "exec", "rubocop"]], ["bundle", "exec", "rspec", "{spec}:{line}"], "3.4.2"],
                 detected.values_at("stack", "checks", "lint", "spec_command", "ruby_version")
  end

  def assert_minitest_and_tool_versions_detection
    repo = create_git_repo("minitest-app")
    write_files(repo, files: {"Gemfile" => "source 'https://rubygems.org'\n", "test/app_test.rb" => "# test\n", ".tool-versions" => "ruby 3.3.8\n"})
    detected = Giraffe::Init::StackDetector.detect_commands(repo)
    assert_equal [["bundle", "exec", "ruby", "-Itest", "{spec}"], "3.3.8"], [detected["spec_command"], detected["ruby_version"]]
  end

  def assert_node_stack(name, lock:, test_cmd:, expected:)
    repo = create_git_repo(name)
    files = {lock => "", "package.json" => JSON.generate("scripts" => {"test" => test_cmd, "lint" => "eslint .", "typecheck" => "tsc --noEmit"})}
    files["tsconfig.json"] = "{}" if expected.first == "typescript"
    write_files(repo, files: files)
    assert_equal expected, Giraffe::Init::StackDetector.detect_commands(repo).values_at("stack", "checks", "spec_command")
  end

  def assert_python_detection
    py = create_git_repo("py-app")
    write_file(py, rel: "pyproject.toml", content: "[tool.uv]\n[tool.ruff]\n")
    assert_equal ["python", [%w[uv run pytest]], [%w[uv run ruff check]], %w[uv run pytest {spec}]],
                 Giraffe::Init::StackDetector.detect_commands(py).values_at("stack", "checks", "lint", "spec_command")
  end

  def assert_go_and_rust_detection
    go = create_git_repo("go-app").tap { |d| write_file(d, rel: "go.mod", content: "module ex\n") }
    rs = create_git_repo("rs-app").tap { |d| write_file(d, rel: "Cargo.toml", content: "[package]\nname='x'\n") }
    assert_equal [[%w[go test ./...]], [%w[cargo test]]],
                 [Giraffe::Init::StackDetector.detect_commands(go)["checks"], Giraffe::Init::StackDetector.detect_commands(rs)["checks"]]
  end

  def assert_docs_and_runner_detection
    repo = create_git_repo("docs-app")
    write_files(repo, files: {"AGENTS.md" => "# doc\n", "README.md" => "# doc\n"})
    assert_equal %w[../AGENTS.md ../README.md], Giraffe::Init::StackDetector.new(repo).instructions(relative_to: File.join(repo, ".giraffe"))
    assert_runner_notes(repo)
  end

  def assert_runner_notes(repo)
    codex_only = Giraffe::Init::StackDetector.new(repo, env: {"PATH" => stub_bins("codex")}).runner_info
    none = Giraffe::Init::StackDetector.new(repo, env: {"PATH" => File.join(tmp, "empty-bin")}).runner_info
    assert_equal ["claude", ["codex"]], codex_only.values_at("runner", "available_runners")
    assert_includes none["runner_note"], "defaulting to claude"
  end
end

class InitCliAndControlTest < Minitest::Test
  include InitFixture

  def test_cli_init_preview_is_read_only_and_write_creates_valid_config_with_doctor
    repo = prepare_ruby_repo("cli-app")
    assert_cli_preview_read_only(repo)
    assert_cli_write_and_force(repo)
  end

  def test_control_init_preview_and_init_write_work_without_preexisting_config
    repo = prepare_ruby_repo("ctrl-app")
    preview = control_no_config("action" => "init_preview", "dir" => repo)
    assert_equal [true, false, "ruby", true], [preview["ok"], preview["exists"], preview.dig("detected", "stack"), preview.dig("doctor_preview", "ok")]
    refute File.exist?(File.join(repo, ".giraffe"))
    assert_control_write_and_refusals(repo)
  end

  private

  def prepare_ruby_repo(name)
    repo = create_git_repo(name, branch: "main")
    write_file(repo, rel: "bin/test", content: "#!/bin/sh\nexit 0\n", executable: true)
    write_file(repo, rel: "README.md", content: "# Demo\n")
    repo
  end

  def assert_cli_preview_read_only(repo)
    out, _err, st = run_cli("init", "--dir", repo, "--json")
    assert st.success?
    refute File.exist?(File.join(repo, ".giraffe"))
    assert_equal [true, false, true], JSON.parse(out).then { |r| [r["ok"], r["exists"], r.dig("doctor_preview", "ok")] }
  end

  def assert_cli_write_and_force(repo)
    out, _err, st = run_cli("init", "--dir", repo, "--write", "--json")
    assert st.success?
    assert_equal [true, true, true], JSON.parse(out).then { |r| [r["ok"], r["written"], r.dig("doctor", "ok")] }
    assert_refuses_overwrite_until_forced(repo)
  end

  def assert_refuses_overwrite_until_forced(repo)
    _o1, err1, st1 = run_cli("init", "--dir", repo, "--write", "--json")
    refute st1.success?
    assert_includes err1, "already exists"
    _o2, _e2, st2 = run_cli("init", "--dir", repo, "--write", "--force", "--json")
    assert st2.success?
  end

  def assert_control_write_and_refusals(repo)
    written = control_no_config("action" => "init_write", "dir" => repo, "force" => false)
    assert_equal [true, true, true], [written["ok"], File.file?(written["config_path"]), written.dig("doctor", "ok")]
    assert_control_refusals(repo)
  end

  def assert_control_refusals(repo)
    _o1, err1, st1 = run_cli("control", stdin: JSON.generate("action" => "init_write", "dir" => repo, "force" => false))
    refute st1.success?
    assert_includes err1, "already exists"
    _o2, _e2, st2 = run_cli("control", stdin: JSON.generate("action" => "init_preview", "dir" => repo, "output" => "../escape.yml"))
    refute st2.success?
  end

  def control_no_config(payload)
    out, err, status = run_cli("control", stdin: JSON.generate(payload))
    assert status.success?, "control failed: #{err}"
    JSON.parse(out)
  end
end
