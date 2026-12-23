# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/checks"
require_relative "../lib/giraffe/git"
require_relative "../lib/giraffe/steps/reproduce/probe"
require_relative "../lib/giraffe/worktree/hydrator"
require_relative "support/turnkey_e2e_fixture"

# Regression tests proving disposable proof checkouts (`git.at_commit`) hydrate allowlisted
# gitignored dependency dirs for REPRODUCE probes, MutationRunner, and RegressionProof without
# running setup_commands on candidate code or leaking secrets.
class ProofCheckoutHydrationUnitTest < Minitest::Test
  include TurnkeyE2eFixture

  REPO_FILES = {
    ".gitignore" => "node_modules/\n.env\n",
    "apps/ledger/package.json" => JSON.generate("name" => "ledger", "scripts" => {"test" => "node --test"}),
    "apps/ledger/src/ledger.js" => "const { sub } = require('@demo/money');\nmodule.exports = { net: (a, b) => sub(a, b) };\n"
  }.freeze
  PROBE_SOURCE = <<~JS
    import { createRequire } from "node:module";
    const require = createRequire(import.meta.url);
    console.log(require(`${process.cwd()}/src/ledger`).net(10, 3));
  JS

  def test_proof_checkouts_hydrate_monorepo_deps_without_setup_commands_or_secret_leaks
    repo, cfg = create_monorepo_with_deps_and_secret
    git = Giraffe::Git.new(on_proof_checkout: Giraffe::Worktree::Hydrator.for_proof(config: cfg))
    assert_hydrated_clean_proof_checkout(repo: repo, git: git)
    assert_probe_succeeds_in_proof_checkout(repo: repo, git: git, cfg: cfg)
  end

  def test_worktree_hydrate_off_disables_proof_checkout_hydration
    assert_nil Giraffe::Worktree::Hydrator.for_proof(config: {"worktree_hydrate" => "off"})
  end

  private

  def create_monorepo_with_deps_and_secret
    repo, _bare = init_repo_with_origin("proof-mono")
    write_repo_files(repo, files: REPO_FILES)
    commit_and_push(repo)
    seed_deps_and_secret(repo)
    [repo, proof_config(repo)]
  end

  def seed_deps_and_secret(repo)
    write_repo_files(repo, files: {
      "apps/ledger/node_modules/@demo/money/index.js" => "module.exports = { sub: (a, b) => a - b };\n",
      "apps/ledger/.env" => "SECRET_KEY=never-copy\n"
    })
  end

  def proof_config(repo)
    {"repo" => File.join(repo, "apps", "ledger"), "git_root" => repo, "repo_subdir" => "apps/ledger",
     "worktree_hydrate" => "auto", "check_timeout" => 30, "sandbox_checks" => false,
     "setup_commands" => [[RbConfig.ruby, "-e", "abort 'setup_commands must not run in proof checkout'"]]}
  end

  def assert_hydrated_clean_proof_checkout(repo:, git:)
    git.at_commit(repo, sha: git.head(repo)) do |tree|
      assert_equal [true, false, ""], [File.file?(File.join(tree, "apps/ledger/node_modules/@demo/money/index.js")),
                                       File.exist?(File.join(tree, "apps/ledger/.env")),
                                       git_in(tree, "status", "--porcelain=v1", "--untracked-files=all")]
    end
  end

  def assert_probe_succeeds_in_proof_checkout(repo:, git:, cfg:)
    probe = Giraffe::Steps::Reproduce::Probe.new(git: git, checks: Giraffe::Checks.new(cfg),
                                                 directory: File.join(tmp, "probe"), config: {"repo_subdir" => "apps/ledger"})
    result = probe.run(PROBE_SOURCE, repo: repo, sha: git.head(repo))
    assert_equal [0, "7", "node stored-probe.mjs"], [result["exit_code"], result["excerpt"].strip, result["command"]]
  end
end

# End-to-end bug-ticket regression test exercising REPRODUCE + BUILD + VERIFY (mutation + regression proof)
# in a Node monorepo subdir importing hydrated gitignored node_modules.
class ProofCheckoutHydrationE2eTest < Minitest::Test
  include TurnkeyE2eFixture

  BUGGY_FILES = {
    ".gitignore" => "node_modules/\n.env\n",
    "apps/ledger/package.json" => JSON.generate("name" => "ledger", "scripts" => {"test" => "node --test"}),
    "apps/ledger/src/ledger.js" => "const { sub } = require('@demo/money');\nmodule.exports = { debit: (a, b) => a + b };\n",
    "apps/ledger/test/ledger.test.js" => "const test = require('node:test');\nconst assert = require('node:assert/strict');\nconst { debit } = require('../src/ledger');\ntest('zero debit', () => assert.equal(debit(5, 0), 5));\n"
  }.freeze
  FIXED_LEDGER = "const { sub } = require('@demo/money');\nmodule.exports = { debit: (a, b) => sub(a, b) };\n"
  FIXED_TEST = <<~JS
    const test = require('node:test');
    const assert = require('node:assert/strict');
    const { debit } = require('../src/ledger');
    test('zero debit', () => assert.equal(debit(5, 0), 5));
    test('subtracts debit', () => assert.equal(debit(10, 3), 7));
  JS
  REPRO_PROBE = <<~JS
    import { createRequire } from "node:module";
    const require = createRequire(import.meta.url);
    const { debit } = require(`${process.cwd()}/src/ledger`);
    if (debit(10, 3) === 7) process.exit(0);
    console.log("DEFECT_REPRODUCED");
    process.exit(1);
  JS
  MUTATION_PATCH = <<~DIFF
    --- a/apps/ledger/src/ledger.js
    +++ b/apps/ledger/src/ledger.js
    @@ -2,1 +2,1 @@
    -module.exports = { debit: (a, b) => sub(a, b) };
    +module.exports = { debit: (a, b) => a + b };
  DIFF

  def test_bug_ticket_reproduce_mutation_and_regression_proof_pass_with_hydrated_monorepo_deps
    ledger, cfg = setup_buggy_monorepo
    run_id = start_via_control(cfg, ticket: {"id" => "PROOF-1", "title" => "Fix debit", "description" => "Subtract b from a."})
    final = wait_for_run(cfg, run_id: run_id) { |row| row["status"] == "verified" }
    assert_all_proofs_passed(ledger: ledger, cfg: cfg, run_id: run_id, final: final)
  end

  private

  def setup_buggy_monorepo
    repo, _bare = init_repo_with_origin("proof-e2e")
    write_repo_files(repo, files: BUGGY_FILES)
    commit_and_push(repo)
    seed_e2e_deps(repo)
    File.join(repo, "apps", "ledger").then { |ledger| [ledger, configure_buggy_ledger(ledger)] }
  end

  def seed_e2e_deps(repo)
    write_repo_files(repo, files: {"apps/ledger/node_modules/@demo/money/index.js" => "module.exports = { sub: (a, b) => a - b };\n",
                                   "apps/ledger/.env" => "SECRET=stay-out\n"})
  end

  def configure_buggy_ledger(ledger)
    cfg = giraffe_json("init", "--dir", ledger, "--write", "--json").fetch("config_path")
    script = write_repo_file(tmp, rel: "proof-e2e-script.json", content: JSON.generate(bug_e2e_script))
    merged = YAML.safe_load(File.read(cfg), aliases: false).merge("runner" => "scripted", "script" => script,
                                                                  "workflow" => {"finish" => "VERIFY"}).merge(non_darwin_sandbox_overrides)
    File.write(cfg, YAML.dump(merged)).then { cfg }
  end

  def bug_e2e_script
    {"triage" => [triage_clear.merge("bug" => true)], "investigate" => Array.new(3) { {"questions" => [], "summary" => "Debit adds.", "findings" => []} },
     "reproduce" => [repro_payload], "plan" => [bug_plan_payload], "build" => [bug_build_payload],
     "review" => [{"questions" => [], "summary" => "Clean", "findings" => []}],
     "audit" => [audit_payload("apps/ledger/src/ledger.js:2")], "spec_audit" => [spec_audit_payload]}
  end

  def bug_build_payload
    {"output" => {"questions" => [], "summary" => "Fix debit and add test"},
     "writes" => {"src/ledger.js" => FIXED_LEDGER, "test/ledger.test.js" => FIXED_TEST}}
  end

  def bug_plan_payload
    base = plan_payload("apps/ledger/src/ledger.js:2")
    base["implementation_plan"]["steps"].first["evidence"] << {"role" => "observed_behavior", "kind" => "reproduction",
                                                               "ref" => "repro_report", "claim" => "Debit adds instead of subtracts"}
    base
  end

  def repro_payload
    {"questions" => [], "source" => REPRO_PROBE, "expected_exit" => 1, "expected_output" => "DEFECT_REPRODUCED",
     "steps" => ["Run debit(10, 3)"], "expected" => "7", "observed" => "13",
     "code_path" => ["apps/ledger/src/ledger.js:2"], "clause_ids" => [CLAUSES[0]], "regression_spec" => "apps/ledger/test/ledger.test.js"}
  end

  def spec_audit_payload
    {"questions" => [], "specs" => [{"ref" => "apps/ledger/test/ledger.test.js:5", "behavior" => "debit subtracts b from a",
                                     "classes" => [], "patch" => MUTATION_PATCH}]}
  end

  def assert_all_proofs_passed(ledger:, cfg:, run_id:, final:)
    obs = control_call(cfg, payload: {"action" => "observe", "id" => run_id})
    verify = read_current_artifact(runs_dir: File.join(ledger, ".giraffe", "runs"), run_id: run_id, final: final, family: "verification")
    assert_equal ["apps/ledger", 0], [obs.dig("project", "repo_subdir"), verify.dig("checks", 0, "exit_code")]
    assert_equal %w[fail fail pass], [verify.dig("spec_audit", "specs", 0, "mutation", "result"),
                                      verify.dig("regression", "base", "result"), verify.dig("regression", "candidate", "result")]
  end

  def read_current_artifact(runs_dir:, run_id:, final:, family:)
    id = node_artifacts(final, family: family).find { |a| a["status"] == "current" }.fetch("artifact_id")
    giraffe_json("artifact", run_id, id, "--runs-dir", runs_dir).fetch("content")
  end
end
