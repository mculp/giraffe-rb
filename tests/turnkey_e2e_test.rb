# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/turnkey_e2e_fixture"

# Unmocked Scenario 1: Ruby cold-start init -> doctor -> control -> batch answer -> approval -> push -> CI repair -> DONE.
class TurnkeyRubyE2eTest < Minitest::Test
  include TurnkeyE2eFixture

  RUBY_FILES = {
    "lib/greeter.rb" => "module Greeter\n  def self.greet = 'wrong'\nend\n",
    "test/greeter_test.rb" => "require 'minitest/autorun'\nrequire_relative '../lib/greeter'\nclass GreeterTest < Minitest::Test\n  def test_greet = assert_equal('hello', Greeter.greet)\nend\n",
    "README.md" => "# Greeter\n"
  }.freeze

  def test_scenario_1_ruby_cold_start_full_lifecycle_with_approval_and_ci_repair
    @repo, @bare = create_failing_ruby_repo
    @env = gh_env(bare, repo_name: "example/greeter")
    @cfg = init_and_doctor_ruby_repo
    run_id = launch_and_drive_ruby_lifecycle
    assert_ruby_delivery(run_id)
  end

  private

  attr_reader :repo, :bare, :env, :cfg

  def create_failing_ruby_repo
    dir, origin = init_repo_with_origin("ruby-app")
    write_repo_files(dir, files: RUBY_FILES)
    commit_and_push(dir)
    [dir, origin]
  end

  def gh_env(origin, repo_name:)
    {"GIRAFFE_E2E_GH_STATE" => File.join(tmp, "gh-state.json"), "GIRAFFE_E2E_ORIGIN" => origin, "GIRAFFE_E2E_REPO" => repo_name}
  end

  def init_and_doctor_ruby_repo
    res = giraffe_json("init", "--dir", repo, "--write", "--json", env: env)
    path = res.fetch("config_path")
    assert_equal ["ruby", true, ["../README.md"]], [res.dig("detected", "stack"), File.file?(path), res.dig("detected", "instructions")]
    assert giraffe_json("doctor", "--config", path, "--json", env: env)["ok"]
    configure_ruby_full_lifecycle(path)
  end

  def configure_ruby_full_lifecycle(path)
    script_path = write_repo_file(tmp, rel: "ruby-script.json", content: JSON.generate(ruby_lifecycle_script))
    parsed = YAML.safe_load(File.read(path), aliases: false).merge(ruby_delivery_overrides(script_path))
    File.write(path, YAML.dump(parsed))
    path
  end

  def ruby_delivery_overrides(script_path)
    {"runner" => "scripted", "script" => script_path, "github_repo" => "example/greeter",
     "poll_seconds" => 0.05, "wait_timeout" => 5, "workflow" => approval_done_workflow}.merge(non_darwin_sandbox_overrides)
  end

  def approval_done_workflow
    {"finish" => "DONE", "nodes" => [{"id" => "w-approve-publish", "kind" => "approval", "name" => "Human Approval",
                                      "before" => "PUBLISH", "after" => [], "prompt" => "Approve publish?"}]}
  end

  def launch_and_drive_ruby_lifecycle
    assert_empty control_call(cfg, payload: {"action" => "observe"}, env: env).fetch("runs")
    refute_empty control_call(cfg, payload: {"action" => "workflows"}, env: env).fetch("entries")
    run_id = start_via_control(cfg, ticket: {"id" => "TURN-1", "title" => "Fix greeter", "description" => "Return hello."}, env: env)
    answer_batch_and_resume(run_id)
    approve_until_delivered(run_id).then { run_id }
  end

  def answer_batch_and_resume(run_id)
    row = wait_for_run(cfg, run_id: run_id, env: env) { |r| r["actions"].include?("answer") }
    answers = row.fetch("questions").to_h { |q| [q.fetch("id"), "Keep it friendly"] }
    giraffe_json("answer", File.join(repo, ".giraffe", "runs", run_id, "run.jsonl"), "--batch", JSON.generate(answers), "--summary", env: env)
    resume_run(run_id)
  end

  def resume_run(run_id)
    ready = control_call(cfg, payload: {"action" => "observe", "id" => run_id}, env: env).fetch("run")
    control_call(cfg, payload: {"action" => "resume", "id" => run_id, "revision" => ready["revision"], "request_id" => SecureRandom.uuid}, env: env)
  end

  def approve_until_delivered(run_id)
    3.times do
      row = wait_for_run(cfg, run_id: run_id, env: env) { |r| r["status"] == "delivered" || r["actions"].include?("approve") }
      return row if row["status"] == "delivered"
      submit_approval(row)
    end
  end

  def submit_approval(row)
    approval_id = row.fetch("questions").find { |q| q["kind"] == "approval" }.fetch("id")
    control_call(cfg, payload: {"action" => "approve", "id" => row["run_id"], "question_id" => approval_id,
                                "revision" => row["revision"], "request_id" => SecureRandom.uuid}, env: env)
    resume_run(row["run_id"])
  end

  def assert_ruby_delivery(run_id)
    final = control_call(cfg, payload: {"action" => "observe", "id" => run_id}, env: env).fetch("run")
    assert_equal "delivered", final["status"]
    assert_pushed_repaired_branch
    assert_completion_and_artifacts(run_id, final: final)
  end

  def assert_pushed_repaired_branch
    branches = git_in(bare, "for-each-ref", "--format=%(refname:short)", "refs/heads").lines.map(&:strip)
    pushed = branches.reject { |b| b == "main" }
    assert_equal 1, pushed.length
    assert_includes git_in(bare, "show", "#{pushed.first}:lib/greeter.rb"), "CI_REPAIR_MARKER"
  end

  def assert_completion_and_artifacts(run_id, final:)
    runs_dir = File.join(repo, ".giraffe", "runs")
    completion = JSON.parse(File.read(File.join(runs_dir, run_id, "completion.json")))
    assert_equal ["delivered", 7, 1], [completion["status"], completion["pr_number"], completion["red_edges"]]
    assert_includes JSON.generate(Giraffe::Run.load(File.join(runs_dir, run_id, "run.jsonl")).state.dig("runtime", "post_publication_feedback")), "missing CI_REPAIR_MARKER"
    assert_ci_and_done_artifacts(runs_dir: runs_dir, run_id: run_id, final: final)
  end

  def assert_ci_and_done_artifacts(runs_dir:, run_id:, final:)
    ci = node_artifacts(final, family: "ci_result").map { |a| giraffe_json("artifact", run_id, a["artifact_id"], "--runs-dir", runs_dir, env: env).dig("content", "overall") }
    done_id = node_artifacts(final, family: "done_manifest").last.fetch("artifact_id")
    done_art = giraffe_json("artifact", run_id, done_id, "--runs-dir", runs_dir, env: env)
    assert_equal [%w[failed passed], "delivered"], [ci, done_art.dig("content", "status")]
  end
end

# Unmocked Scenarios 2 & 3: Node cold-start + 3-line VERIFY config, and Control onboarding round-trip without config.
class TurnkeyNodeAndControlE2eTest < Minitest::Test
  include TurnkeyE2eFixture

  NODE_FILES = {
    "package.json" => JSON.generate("name" => "demo", "type" => "module", "scripts" => {"test" => "node --test"}),
    "math.mjs" => "export function add(a, b) { return a - b; }\n",
    "math.test.mjs" => "import test from 'node:test';\nimport assert from 'node:assert/strict';\nimport { add } from './math.mjs';\ntest('adds', () => assert.equal(add(2, 3), 5));\n"
  }.freeze

  def test_scenario_2_node_cold_start_and_minimal_three_line_verify_only_config
    repo, bare = create_failing_node_repo
    assert_node_init(repo)
    cfg = write_minimal_node_config(repo)
    assert_minimal_node_defaults_and_doctor(cfg, repo: repo)
    assert_node_verify_only_delivery(cfg, repo: repo, bare: bare)
  end

  def test_scenario_3_control_init_preview_and_init_write_without_preexisting_config
    repo, _bare = init_repo_with_origin("unconfigured")
    write_repo_file(repo, rel: "bin/test", content: "#!/bin/sh\nexit 0\n", executable: true)
    write_repo_file(repo, rel: "README.md", content: "# Brand New Repo\n")
    commit_and_push(repo)
    assert_control_onboarding_round_trip(repo)
  end

  private

  def create_failing_node_repo
    repo, bare = init_repo_with_origin("node-app")
    write_repo_files(repo, files: NODE_FILES)
    commit_and_push(repo)
    [repo, bare]
  end

  def assert_node_init(repo)
    init_res = giraffe_json("init", "--dir", repo, "--write", "--json")
    assert_equal ["node", true], [init_res.dig("detected", "stack"), init_res.dig("doctor", "ok")]
  end

  def write_minimal_node_config(repo)
    write_repo_file(repo, rel: ".giraffe/config.yml", content: "checks:\n  - [\"node\", \"--test\"]\nworkflow:\n  finish: VERIFY\nrunner: scripted\n")
  end

  def assert_minimal_node_defaults_and_doctor(cfg, repo:)
    loaded = Giraffe::Config.load(cfg)
    assert_equal [repo, File.join(repo, ".giraffe", "runs"), "local", "origin/main", "main", nil, ["node", "--test", "{spec}"]],
                 loaded.data.values_at("repo", "runs_dir", "store", "base", "pr_base", "github_repo", "spec_command")
    assert giraffe_json("doctor", "--config", cfg, "--json")["ok"]
  end

  def assert_node_verify_only_delivery(cfg, repo:, bare:)
    append_node_run_config(cfg)
    run_id = start_via_control(cfg, ticket: {"id" => "NODE-1", "title" => "Fix add", "description" => "Return a + b."})
    final = wait_for_run(cfg, run_id: run_id) { |r| r["status"] == "verified" }
    assert_node_verified_without_push(repo: repo, bare: bare, run_id: run_id, final: final)
  end

  def append_node_run_config(cfg)
    script_path = write_repo_file(tmp, rel: "node-script.json", content: JSON.generate(node_verify_script))
    extras = non_darwin_sandbox_overrides.map { |k, v| "#{k}: #{JSON.generate(v)}\n" }.join
    File.write(cfg, "#{File.read(cfg)}script: #{JSON.generate(script_path)}\n#{extras}")
  end

  def assert_node_verified_without_push(repo:, bare:, run_id:, final:)
    assert_equal ["main"], git_in(bare, "for-each-ref", "--format=%(refname:short)", "refs/heads").lines.map(&:strip)
    verification = node_artifacts(final, family: "verification").find { |a| a["status"] == "current" }
    art = giraffe_json("artifact", run_id, verification.fetch("artifact_id"), "--runs-dir", File.join(repo, ".giraffe", "runs"))
    assert_equal 0, art.dig("content", "checks", 0, "exit_code")
  end

  def assert_control_onboarding_round_trip(repo)
    preview = control_call(nil, payload: {"action" => "init_preview", "dir" => repo})
    assert_equal [true, false, true], [preview["ok"], preview["exists"], preview.dig("doctor_preview", "ok")]
    refute File.exist?(File.join(repo, ".giraffe"))
    assert_control_post_write_checks(control_call(nil, payload: {"action" => "init_write", "dir" => repo, "force" => false}))
  end

  def assert_control_post_write_checks(written)
    cfg = written.fetch("config_path")
    assert_equal [true, true], [written["ok"], written.dig("doctor", "ok")]
    assert control_call(cfg, payload: {"action" => "doctor"})["ok"]
    obs = control_call(cfg, payload: {"action" => "observe"})
    assert_equal [[], "local", 1], [obs["runs"], obs.dig("project", "store"), obs.dig("project", "checks")]
  end
end
