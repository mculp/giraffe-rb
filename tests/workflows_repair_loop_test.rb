# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "rbconfig"
require "tmpdir"
require_relative "tool_gate_repair_test"
require_relative "../lib/giraffe/graph_view"

# End to end: a declared, bounded VERIFY -> BUILD loop. A failing check returns the run to Build, and the
# check runs again on the new candidate. The earlier result is kept in history and never counts for the new one.
class WorkflowsRepairLoopTest < ToolGateRepairTest
  # Reuse the helpers only; the inherited tests already run in ToolGateRepairTest.
  undef_method(*ToolGateRepairTest.instance_methods(false).grep(/\Atest_/))

  LOOP = {"trigger" => "VERIFY", "target" => "BUILD", "exit" => "checks_pass", "retries" => 2}.freeze

  def test_failed_validation_returns_to_build_and_checks_rerun_on_the_new_candidate
    repo = fixture_repo
    tools = {"Sandi" => {"version" => "1.0.0", "role" => "check", "argv" => [RbConfig.ruby, ".tools/sandi.rb", "--report"],
                         "inputs" => [], "outputs" => %w[pass counts regressed excerpt],
                         "capabilities" => {"network" => false, "writes" => false},
                         "limits" => {"timeout_seconds" => 60, "max_output_bytes" => 20_000}}}
    sandi = {"id" => "w-sandi", "name" => "Sandi", "kind" => "tool", "tool" => "Sandi", "inputs" => {}, "after" => [], "before" => "VERIFY"}
    run = Giraffe::Run.start(config_for(repo, tools: tools, nodes: [sandi]), ticket: TICKET)
    builds = [
      {"output" => {"questions" => [], "summary" => "First draft"}, "writes" => {"lib/acme/report.rb" => "module Acme\n  class Report\n    def title = \"#{'x' * 90}\"\n  end\nend\n"}},
      {"output" => {"questions" => [], "summary" => "Fixed line length"}, "writes" => {"lib/acme/report.rb" => "module Acme\n  class Report\n    def title = \"ok\"\n  end\nend\n"}}
    ]

    state = Giraffe::Harness.new(run, runner: Giraffe::Runners::Scripted.new(script(builds))).run

    assert_equal "verified", state["status"]
    rec = state.dig("runtime", "workflow_progress", "w-sandi")
    first = rec["history"].first
    assert_equal ["failed"], rec["history"].map { |row| row["status"] }
    assert_equal "completed", rec["status"]
    assert_equal 2, rec["iteration"]
    refute_equal first["candidate_sha"], rec["candidate_sha"], "the check must run again on a new candidate"
    assert_nil rec["evidence"], "the passing result carries no failure evidence from the earlier candidate"
    edges = run.coordinator.snapshot.fetch("edges")
    assert edges.any? { |e| e["from"] == "w-sandi" && e["to"] == "BUILD" }
    refute edges.any? { |e| e["from"] == "VERIFY" && e["to"] == "BUILD" }
    assert_equal [LOOP], state.dig("config", "workflow_snapshot", "loops"), "the declared loop is pinned to the run"
    snapshot = Giraffe::GraphView.new(run).snapshot
    assert_equal 1, snapshot["retries"].size
    assert_equal "w-sandi", snapshot["retries"].first["trigger"]
    assert_equal 1, snapshot["retries"].first["remaining"]
    refute_empty snapshot["retries"].first["reason"]
  end

  def test_pre_build_skip_and_cross_stage_edge_execute_and_stay_visible_in_run_history
    @extra_workflow = {
      "skips" => [{"node" => "REPRODUCE", "reason" => "Feature with deterministic unit specs"}],
      "edges" => [{"from" => "WORKTREE", "to" => "INVESTIGATE"}]
    }
    repo = fixture_repo
    run = Giraffe::Run.start(config_for(repo, tools: {}, nodes: []), ticket: TICKET)
    builds = [{"output" => {"questions" => [], "summary" => "Clean change"}, "writes" => {"lib/acme/report.rb" => "module Acme\n  class Report\n    def title = \"ok\"\n  end\nend\n"}}]

    state = Giraffe::Harness.new(run, runner: Giraffe::Runners::Scripted.new(script(builds))).run

    assert_equal "verified", state["status"]
    attempts = run.coordinator.snapshot.fetch("attempts").values
    worktree = attempts.find { |a| a["node"] == "WORKTREE" }
    investigate = attempts.find { |a| a["node"] == "INVESTIGATE" }
    assert_operator investigate["start_seq"], :>, worktree["done_seq"], "cross-stage edge WORKTREE -> INVESTIGATE must be enforced"
    assert_nil attempts.find { |a| a["node"] == "REPRODUCE" }, "skipped REPRODUCE must not run"

    snapshot = Giraffe::GraphView.new(run).snapshot
    repro = snapshot["nodes"].find { |n| n["id"] == "REPRODUCE" }
    assert_equal "skipped", repro["status"]
    assert_equal "skipped", repro["run_state"]
    assert_equal "Feature with deterministic unit specs", repro.dig("skip", "reason")
    skip_row = snapshot["skips"].find { |row| row["node"] == "REPRODUCE" }
    assert skip_row
    assert_equal "Feature with deterministic unit specs", skip_row["reason"]
    assert_equal true, skip_row["current"]
  end

  # The finite budget stops a run that never converges: with one retry, a second failed candidate is not retried.
  def test_an_exhausted_retry_budget_stops_the_run
    @retries = 1
    repo = fixture_repo
    tools = {"Sandi" => {"version" => "1.0.0", "role" => "check", "argv" => [RbConfig.ruby, ".tools/sandi.rb", "--report"],
                         "inputs" => [], "outputs" => %w[pass counts regressed excerpt],
                         "capabilities" => {"network" => false, "writes" => false},
                         "limits" => {"timeout_seconds" => 60, "max_output_bytes" => 20_000}}}
    sandi = {"id" => "w-sandi", "name" => "Sandi", "kind" => "tool", "tool" => "Sandi", "inputs" => {}, "after" => [], "before" => "VERIFY"}
    run = Giraffe::Run.start(config_for(repo, tools: tools, nodes: [sandi]), ticket: TICKET)
    long = ->(summary, width) { {"output" => {"questions" => [], "summary" => summary}, "writes" => {"lib/acme/report.rb" => "module Acme\n  class Report\n    def title = \"#{'x' * width}\"\n  end\nend\n"}} }
    builds = [long.call("First", 90), long.call("Second", 91), long.call("Third", 92)]
    state = begin
      Giraffe::Harness.new(run, runner: Giraffe::Runners::Scripted.new(script(builds))).run
    rescue Giraffe::Error, PrGraph::ContractError => e
      {"status" => "stopped", "error" => e.message}
    end
    refute_equal "verified", state["status"]
    assert_match(/VERIFY repair loop to BUILD exhausted its retry budget of 1/, state.inspect)
    used = run.coordinator.snapshot.fetch("edges").count { |e| e["from"] == "w-sandi" && e["to"] == "BUILD" }
    assert_equal 1, used
  end

  def test_declared_loop_directly_on_added_tool_node_enforces_its_budget_and_attributes_retries
    @loop_override = {"trigger" => "w-sandi", "target" => "BUILD", "exit" => "checks_pass", "retries" => 1}
    repo = fixture_repo
    tools = {"Sandi" => {"version" => "1.0.0", "role" => "check", "argv" => [RbConfig.ruby, ".tools/sandi.rb", "--report"],
                         "inputs" => [], "outputs" => %w[pass counts regressed excerpt],
                         "capabilities" => {"network" => false, "writes" => false},
                         "limits" => {"timeout_seconds" => 60, "max_output_bytes" => 20_000}}}
    sandi = {"id" => "w-sandi", "name" => "Sandi", "kind" => "tool", "tool" => "Sandi", "inputs" => {}, "after" => [], "before" => "VERIFY"}
    run = Giraffe::Run.start(config_for(repo, tools: tools, nodes: [sandi]), ticket: TICKET)
    long = ->(summary, width) { {"output" => {"questions" => [], "summary" => summary}, "writes" => {"lib/acme/report.rb" => "module Acme\n  class Report\n    def title = \"#{'x' * width}\"\n  end\nend\n"}} }
    builds = [long.call("First", 90), long.call("Second", 91)]
    state = begin
      Giraffe::Harness.new(run, runner: Giraffe::Runners::Scripted.new(script(builds))).run
    rescue Giraffe::Error, PrGraph::ContractError => e
      {"status" => "stopped", "error" => e.message}
    end
    refute_equal "verified", state["status"]
    assert_match(/w-sandi repair loop to BUILD exhausted its retry budget of 1/, state.inspect)
    snapshot = Giraffe::GraphView.new(run).snapshot
    assert_equal "w-sandi", snapshot["retries"].first["trigger"]
    assert_equal 0, snapshot["retries"].first["remaining"]
  end

  private

  # Same as the shared helper, with the bounded loop declared in the workflow.
  def config_for(repo, tools:, nodes:)
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => repo, "runs_dir" => File.join(@root, "runs"),
      "github_repo" => "example/app", "base" => "HEAD", "pr_base" => "main", "runner" => "scripted",
      "sandbox_checks" => false, "checks" => [[RbConfig.ruby, "-e", "exit 0"]],
      "spec_command" => [RbConfig.ruby, "{spec}"], "workflow_tools" => tools,
      "workflow" => {"name" => "Tool gate", "finish" => "VERIFY", "nodes" => nodes, "loops" => [@loop_override || LOOP.merge("retries" => @retries || LOOP["retries"])]}.merge(@extra_workflow || {})
    ))
  end
end
