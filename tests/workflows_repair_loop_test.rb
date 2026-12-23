# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/workflow_repair_helpers"

# End to end: declared bounded repair loops, pre-build skips, and cross-stage edges.
class WorkflowsRepairLoopTest < Minitest::Test
  include WorkflowRepairFixtures

  def test_failed_validation_returns_to_build_and_checks_rerun_on_the_new_candidate
    subject = Giraffe::Run.start(config_for(fixture_repo, tools: sandi_tools, nodes: [sandi_node]), ticket: TICKET)
    builds = [report_build(summary: "First draft", body: "x" * 90), report_build(summary: "Fixed line length", body: "ok")]
    state = Giraffe::Harness.new(subject, runner: Giraffe::Runners::Scripted.new(script(builds))).run
    assert_sandi_repair_state(state)
    assert_sandi_repair_graph(subject, state: state)
  end

  def test_pre_build_skip_and_cross_stage_edge_execute_and_stay_visible_in_run_history
    @extra_workflow = {"skips" => [{"node" => "REPRODUCE", "reason" => "Feature with deterministic unit specs"}],
                       "edges" => [{"from" => "WORKTREE", "to" => "INVESTIGATE"}], "settings" => {"INVESTIGATE" => {"enabled" => true}}}
    subject = Giraffe::Run.start(config_for(fixture_repo, tools: {}, nodes: []), ticket: TICKET)
    state = Giraffe::Harness.new(subject, runner: Giraffe::Runners::Scripted.new(script([report_build(summary: "Clean change", body: "ok")]))).run
    assert_skip_and_edge_execution(subject, state: state)
  end

  private

  def assert_sandi_repair_state(state)
    rec = state.dig("runtime", "workflow_progress", "w-sandi")
    assert_equal ["verified", ["failed"], "completed", 2, nil], [state["status"], rec["history"].map { |row| row["status"] }, rec["status"], rec["iteration"], rec["evidence"]]
    refute_equal rec["history"].first["candidate_sha"], rec["candidate_sha"], "the check must run again on a new candidate"
  end

  def assert_sandi_repair_graph(subject, state:)
    edges = subject.coordinator.snapshot.fetch("edges")
    assert edges.any? { |e| e["from"] == "w-sandi" && e["to"] == "BUILD" }
    refute edges.any? { |e| e["from"] == "VERIFY" && e["to"] == "BUILD" }
    assert_equal [DEFAULT_LOOP], state.dig("config", "workflow_snapshot", "loops"), "the declared loop is pinned to the run"
    assert_retry_snapshot(Giraffe::GraphView.new(subject).snapshot)
  end

  def assert_retry_snapshot(snapshot)
    assert_equal [1, "w-sandi", 1], [snapshot["retries"].size, snapshot["retries"].first["trigger"], snapshot["retries"].first["remaining"]]
    refute_empty snapshot["retries"].first["reason"]
  end

  def assert_skip_and_edge_execution(subject, state:)
    assert_equal "verified", state["status"]
    attempts = subject.coordinator.snapshot.fetch("attempts").values
    assert_operator attempts.find { |a| a["node"] == "INVESTIGATE" }["start_seq"], :>, attempts.find { |a| a["node"] == "WORKTREE" }["done_seq"]
    assert_nil attempts.find { |a| a["node"] == "REPRODUCE" }, "skipped REPRODUCE must not run"
    assert_skip_snapshot(Giraffe::GraphView.new(subject).snapshot)
  end

  def assert_skip_snapshot(snapshot)
    repro = snapshot["nodes"].find { |n| n["id"] == "REPRODUCE" }
    assert_equal ["skipped", "skipped", "Feature with deterministic unit specs"], [repro["status"], repro["run_state"], repro.dig("skip", "reason")]
    skip_row = snapshot["skips"].find { |row| row["node"] == "REPRODUCE" }
    assert_equal ["Feature with deterministic unit specs", true], [skip_row["reason"], skip_row["current"]]
  end
end

# Finite retry budgets stop runs that do not converge, on both core stages and added tool nodes.
class WorkflowsRepairLoopBudgetTest < Minitest::Test
  include WorkflowRepairFixtures

  def test_an_exhausted_retry_budget_stops_the_run
    @retries = 1
    subject = Giraffe::Run.start(config_for(fixture_repo, tools: sandi_tools, nodes: [sandi_node]), ticket: TICKET)
    builds = [report_build(summary: "First", body: "x" * 90), report_build(summary: "Second", body: "x" * 91), report_build(summary: "Third", body: "x" * 92)]
    state = run_harness_stopping(subject, builds: builds)
    assert_exhausted_verify_budget(subject, state: state)
  end

  def test_declared_loop_directly_on_added_tool_node_enforces_its_budget_and_attributes_retries
    @loop_override = {"trigger" => "w-sandi", "target" => "BUILD", "exit" => "checks_pass", "retries" => 1}
    subject = Giraffe::Run.start(config_for(fixture_repo, tools: sandi_tools, nodes: [sandi_node]), ticket: TICKET)
    builds = [report_build(summary: "First", body: "x" * 90), report_build(summary: "Second", body: "x" * 91)]
    state = run_harness_stopping(subject, builds: builds)
    assert_exhausted_tool_budget(subject, state: state)
  end

  private

  def assert_exhausted_verify_budget(subject, state:)
    refute_equal "verified", state["status"]
    assert_match(/VERIFY repair loop to BUILD exhausted its retry budget of 1/, state.inspect)
    assert_equal 1, subject.coordinator.snapshot.fetch("edges").count { |e| e["from"] == "w-sandi" && e["to"] == "BUILD" }
  end

  def assert_exhausted_tool_budget(subject, state:)
    refute_equal "verified", state["status"]
    assert_match(/w-sandi repair loop to BUILD exhausted its retry budget of 1/, state.inspect)
    retry_row = Giraffe::GraphView.new(subject).snapshot["retries"].first
    assert_equal ["w-sandi", 0], [retry_row["trigger"], retry_row["remaining"]]
  end
end
