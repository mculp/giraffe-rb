# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/git"
require_relative "../lib/giraffe/worktree/hydrator"
require_relative "support/turnkey_e2e_fixture"
require_relative "support/messy_repo_e2e_scripts"

# Unmocked Scenario 1: Node repo with gitignored node_modules/, .env secret isolation, and setup_commands.
class MessyNodeHydrationE2eTest < Minitest::Test
  include TurnkeyE2eFixture
  include MessyRepoE2eScripts

  NODE_FILES = {
    ".gitignore" => "node_modules/\n.env\nsetup.marker\n",
    "package.json" => JSON.generate("name" => "hydrated-demo", "scripts" => {"test" => "node --test"}),
    "calc.js" => "const { factor } = require('fake-pkg');\nmodule.exports = { scale: (n) => n + factor };\n",
    "calc.test.js" => "const test = require('node:test');\nconst assert = require('node:assert/strict');\nconst { scale } = require('./calc.js');\ntest('scales with fake-pkg', () => assert.equal(scale(4), 40));\n"
  }.freeze

  def test_scenario_1_node_hydration_secret_isolation_and_setup_commands
    repo = create_node_repo_with_deps_and_secret
    cfg = init_and_configure_node_repo(repo)
    run_id = start_via_control(cfg, ticket: {"id" => "MESSY-1", "title" => "Fix scale", "description" => "Multiply by factor."})
    final = wait_for_run(cfg, run_id: run_id) { |row| row["status"] == "verified" }
    assert_hydrated_worktree_and_clean_verification(repo: repo, run_id: run_id, final: final)
  end

  private

  def create_node_repo_with_deps_and_secret
    repo, _bare = init_repo_with_origin("node-hydrated")
    write_repo_files(repo, files: NODE_FILES)
    commit_and_push(repo)
    write_repo_files(repo, files: {"node_modules/fake-pkg/index.js" => "module.exports = { factor: 10 };\n", ".env" => "SECRET_TOKEN=must-not-copy\n"})
    repo
  end

  def init_and_configure_node_repo(repo)
    cfg = giraffe_json("init", "--dir", repo, "--write", "--json").fetch("config_path")
    script = write_repo_file(tmp, rel: "node-hydrated-script.json", content: JSON.generate(hydrated_node_script))
    File.write(cfg, YAML.dump(YAML.safe_load(File.read(cfg), aliases: false).merge(node_overrides(script))))
    assert giraffe_json("doctor", "--config", cfg, "--json")["ok"]
    cfg
  end

  def node_overrides(script)
    cmd = [RbConfig.ruby, "-e", "abort 'git creds enabled' unless ENV['GIT_TERMINAL_PROMPT'] == '0'; File.write('setup.marker', 'ok')"]
    {"runner" => "scripted", "script" => script, "setup_commands" => [cmd],
     "workflow" => {"finish" => "VERIFY"}}.merge(non_darwin_sandbox_overrides)
  end

  def assert_hydrated_worktree_and_clean_verification(repo:, run_id:, final:)
    runs_dir = File.join(repo, ".giraffe", "runs")
    tree = File.join(runs_dir, run_id, "worktree")
    assert_equal [false, "ok", ""], [File.exist?(File.join(tree, ".env")), File.read(File.join(tree, "setup.marker")),
                                      git_in(tree, "status", "--porcelain=v1", "--untracked-files=all")]
    assert_manifest_and_verify_artifacts(runs_dir: runs_dir, run_id: run_id, final: final)
  end

  def assert_manifest_and_verify_artifacts(runs_dir:, run_id:, final:)
    manifest = artifact_content(runs_dir: runs_dir, run_id: run_id, final: final, family: "worktree_manifest")
    verify = artifact_content(runs_dir: runs_dir, run_id: run_id, final: final, family: "verification")
    assert_equal ["node_modules", 0, 0], [manifest.dig("hydrated", 0, "path"), manifest.dig("setup_commands", 0, "exit_code"),
                                          verify.dig("checks", 0, "exit_code")]
  end

  def artifact_content(runs_dir:, run_id:, final:, family:)
    id = node_artifacts(final, family: family).find { |row| row["status"] == "current" }.fetch("artifact_id")
    giraffe_json("artifact", run_id, id, "--runs-dir", runs_dir).fetch("content")
  end
end

# Unmocked Scenario 2: Monorepo subdirectory (apps/billing/) init, doctor, worktree, build, and verify.
class MessyMonorepoSubdirE2eTest < Minitest::Test
  include TurnkeyE2eFixture
  include MessyRepoE2eScripts

  MONOREPO_FILES = {
    "apps/web/README.md" => "# Web App\n",
    "apps/billing/README.md" => "# Billing Package\n",
    "apps/billing/lib/invoice.rb" => "module Invoice\n  def self.total(cents) = cents - 1\nend\n",
    "apps/billing/test/invoice_test.rb" => "require 'minitest/autorun'\nrequire_relative '../lib/invoice'\nclass InvoiceTest < Minitest::Test\n  def test_total = assert_equal(500, Invoice.total(500))\nend\n"
  }.freeze

  def test_scenario_2_monorepo_subdirectory_turnkey_init_doctor_build_verify
    monorepo, billing = create_monorepo
    cfg = init_and_doctor_billing(billing)
    run_id = start_via_control(cfg, ticket: {"id" => "MONO-1", "title" => "Fix invoice", "description" => "Return exact cents."})
    final = wait_for_run(cfg, run_id: run_id) { |row| row["status"] == "verified" }
    assert_monorepo_verified(monorepo: monorepo, billing: billing, run_id: run_id, final: final)
  end

  private

  def create_monorepo
    monorepo, _bare = init_repo_with_origin("monorepo")
    write_repo_files(monorepo, files: MONOREPO_FILES)
    commit_and_push(monorepo)
    [monorepo, File.join(monorepo, "apps", "billing")]
  end

  def init_and_doctor_billing(billing)
    res = giraffe_json("init", "--dir", billing, "--write", "--json")
    cfg = res.fetch("config_path")
    assert_equal ["ruby", "apps/billing", true], [res.dig("detected", "stack"), res.dig("detected", "repo_subdir"),
                                                  giraffe_json("doctor", "--config", cfg, "--json")["ok"]]
    configure_billing_script(cfg)
  end

  def configure_billing_script(cfg)
    script = write_repo_file(tmp, rel: "billing-script.json", content: JSON.generate(monorepo_billing_script))
    parsed = YAML.safe_load(File.read(cfg), aliases: false).merge("runner" => "scripted", "script" => script,
                                                                  "workflow" => {"finish" => "VERIFY"}).merge(non_darwin_sandbox_overrides)
    File.write(cfg, YAML.dump(parsed))
    cfg
  end

  def assert_monorepo_verified(monorepo:, billing:, run_id:, final:)
    runs_dir = File.join(billing, ".giraffe", "runs")
    tree = File.join(runs_dir, run_id, "worktree")
    assert_equal File.realpath(monorepo), Giraffe::Config.load(File.join(billing, ".giraffe", "config.yml"))["git_root"]
    assert_monorepo_subdir_visibility(billing: billing, runs_dir: runs_dir, run_id: run_id, final: final)
    assert_monorepo_tree_and_check(tree: tree, runs_dir: runs_dir, run_id: run_id, final: final)
  end

  def assert_monorepo_subdir_visibility(billing:, runs_dir:, run_id:, final:)
    obs = control_call(File.join(billing, ".giraffe", "config.yml"), payload: {"action" => "observe", "id" => run_id})
    wm_id = node_artifacts(final, family: "worktree_manifest").find { |a| a["status"] == "current" }.fetch("artifact_id")
    wm = giraffe_json("artifact", run_id, wm_id, "--runs-dir", runs_dir).fetch("content")
    assert_equal %w[apps/billing apps/billing], [obs.dig("project", "repo_subdir"), wm["repo_subdir"]]
  end

  def assert_monorepo_tree_and_check(tree:, runs_dir:, run_id:, final:)
    verify_id = node_artifacts(final, family: "verification").find { |a| a["status"] == "current" }.fetch("artifact_id")
    verify = giraffe_json("artifact", run_id, verify_id, "--runs-dir", runs_dir).fetch("content")
    assert_equal [true, 0, true], [File.file?(File.join(tree, "apps", "web", "README.md")), verify.dig("checks", 0, "exit_code"),
                                   File.read(File.join(tree, "apps", "billing", "lib", "invoice.rb")).include?("def self.total(cents) = cents")]
  end
end

# Unmocked Scenario 3: Dirty primary checkout on local-only trunk branch with zero origin remote.
class MessyDirtyTrunkLocalE2eTest < Minitest::Test
  include TurnkeyE2eFixture
  include MessyRepoE2eScripts

  LOCAL_FILES = {
    "lib/counter.rb" => "module Counter\n  def self.next(n) = n\nend\n",
    "test/counter_test.rb" => "require 'minitest/autorun'\nrequire_relative '../lib/counter'\nclass CounterTest < Minitest::Test\n  def test_next = assert_equal(2, Counter.next(1))\nend\n",
    "README.md" => "# Counter\n"
  }.freeze
  DIRTY_EDIT = "module Counter\n  # uncommitted WIP in primary checkout\n  def self.next(n) = n + 99\nend\n"
  SCRATCH_CONTENT = "unsaved local developer notes\n"

  def test_scenario_3_dirty_primary_checkout_on_local_only_trunk_branch
    repo = create_dirty_local_trunk_repo
    cfg = init_and_doctor_local_trunk(repo)
    run_id = start_via_control(cfg, ticket: {"id" => "TRUNK-1", "title" => "Fix counter", "description" => "Return n + 1."})
    final = wait_for_run(cfg, run_id: run_id) { |row| row["status"] == "verified" }
    assert_local_trunk_verified_and_primary_untouched(repo: repo, run_id: run_id, final: final)
  end

  private

  def create_dirty_local_trunk_repo
    repo = File.join(tmp, "local-trunk").tap { |dir| FileUtils.mkdir_p(dir) }
    init_trunk_commit(repo)
    write_repo_files(repo, files: {"lib/counter.rb" => DIRTY_EDIT, "scratch.tmp" => SCRATCH_CONTENT})
    repo
  end

  def init_trunk_commit(repo)
    git_in(repo, "init", "-q", "-b", "trunk")
    configure_git_identity(repo)
    write_repo_files(repo, files: LOCAL_FILES)
    git_in(repo, "add", ".")
    git_in(repo, "commit", "-q", "-m", "initial trunk")
  end

  def init_and_doctor_local_trunk(repo)
    res = giraffe_json("init", "--dir", repo, "--write", "--json")
    cfg = res.fetch("config_path")
    assert_equal ["trunk", nil, true], [res.dig("detected", "base"), res.dig("detected", "github_repo"),
                                        giraffe_json("doctor", "--config", cfg, "--json")["ok"]]
    configure_trunk_script(cfg)
  end

  def configure_trunk_script(cfg)
    script = write_repo_file(tmp, rel: "trunk-script.json", content: JSON.generate(dirty_trunk_script))
    parsed = YAML.safe_load(File.read(cfg), aliases: false).merge("runner" => "scripted", "script" => script).merge(non_darwin_sandbox_overrides)
    File.write(cfg, YAML.dump(parsed))
    cfg
  end

  def assert_local_trunk_verified_and_primary_untouched(repo:, run_id:, final:)
    runs_dir = File.join(repo, ".giraffe", "runs")
    verify_id = node_artifacts(final, family: "verification").find { |a| a["status"] == "current" }.fetch("artifact_id")
    verify = giraffe_json("artifact", run_id, verify_id, "--runs-dir", runs_dir).fetch("content")
    assert_equal [0, false], [verify.dig("checks", 0, "exit_code"), File.exist?(File.join(runs_dir, run_id, "worktree", "scratch.tmp"))]
    assert_equal [DIRTY_EDIT, SCRATCH_CONTENT], [File.read(File.join(repo, "lib", "counter.rb")), File.read(File.join(repo, "scratch.tmp"))]
  end
end

# Security & cross-platform invariants for Worktree::Hydrator and config validation.
class WorktreeHydratorSecurityTest < Minitest::Test
  include TurnkeyE2eFixture

  def test_linux_symlink_hydration_hides_trailing_slash_ignore_and_blocks_escaping_symlinks
    repo, tree = create_hydration_fixture
    result = hydrate(repo: repo, tree: tree, host_os: "linux-gnu")
    assert_equal [{"path" => "node_modules", "mode" => "symlink"}], result["hydrated"]
    assert_clean_symlink_isolation(tree)
  end

  def test_worktree_hydrate_off_skips_deps_and_failing_setup_command_raises_loudly
    repo, tree = create_hydration_fixture
    cfg = {"repo" => repo, "git_root" => repo, "worktree_hydrate" => "off", "check_timeout" => 30,
           "setup_commands" => [[RbConfig.ruby, "-e", "warn 'boom-detail'; exit 7"]]}
    err = assert_raises(Giraffe::Error) { Giraffe::Worktree::Hydrator.new(config: cfg, git: Giraffe::Git.new, worktree: tree).call }
    assert_equal [false, true], [File.exist?(File.join(tree, "node_modules")), err.message.include?("boom-detail")]
  end

  def test_validator_rejects_invalid_worktree_hydrate_and_setup_commands
    repo, _bare = init_repo_with_origin("val-test")
    write_repo_file(repo, rel: "README.md", content: "# Val\n")
    commit_and_push(repo)
    assert_raises(Giraffe::Error) { Giraffe::Config.load(write_repo_file(repo, rel: ".giraffe/bad1.yml", content: "worktree_hydrate: always\n")) }
    assert_raises(Giraffe::Error) { Giraffe::Config.load(write_repo_file(repo, rel: ".giraffe/bad2.yml", content: "setup_commands: ['echo hi']\n")) }
  end

  private

  def assert_clean_symlink_isolation(tree)
    assert_equal ["", true, false, false],
                 [git_in(tree, "status", "--porcelain=v1", "--untracked-files=all"), File.symlink?(File.join(tree, "node_modules")),
                  File.exist?(File.join(tree, ".venv")), File.exist?(File.join(tree, ".env"))]
  end

  def create_hydration_fixture
    repo, _bare = init_repo_with_origin("hydrate-sec")
    write_repo_files(repo, files: {".gitignore" => "node_modules/\n.venv/\n.env\n", "README.md" => "# Sec\n"})
    commit_and_push(repo)
    seed_hydration_dirs(repo)
    [repo, cut_worktree(repo)]
  end

  def seed_hydration_dirs(repo)
    write_repo_file(repo, rel: "node_modules/pkg/index.js", content: "module.exports = 1;\n")
    write_repo_file(repo, rel: ".env", content: "SECRET=nope\n")
    outside = File.join(tmp, "outside-venv").tap { |dir| FileUtils.mkdir_p(dir) }
    File.symlink(outside, File.join(repo, ".venv"))
  end

  def cut_worktree(repo)
    tree = File.join(tmp, "wt-sec")
    Giraffe::Git.new.worktree(repo: repo, path: tree, branch: "codex/test-sec", base: "main")
    tree
  end

  def hydrate(repo:, tree:, host_os:)
    cfg = {"repo" => repo, "git_root" => repo, "worktree_hydrate" => "auto", "setup_commands" => [], "check_timeout" => 30}
    Giraffe::Worktree::Hydrator.new(config: cfg, git: Giraffe::Git.new, worktree: tree, options: {host_os: host_os}).call
  end
end
