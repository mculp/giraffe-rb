# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/workflow_graph_view_helpers"
require_relative "support/observer_run_fixture"
require_relative "../lib/giraffe/observer"

# Each attempt's times, whether it is executing, and the models its calls ran on, as GraphView publishes them.
class AttemptTimelineTest < Minitest::Test
  include WorkflowGraphViewSupport::Fixtures

  def test_a_failed_unpriced_call_leaves_its_attempt_inactive_and_the_retrys_model_is_the_active_one
    Giraffe::CallLedger.new(subject).failed(reserve("a1", model: "model-a"), usage: nil)
    reserve("a2", model: "model-b")
    failed, retried = attempts_of("TRIAGE", closed("TRIAGE", id: "a1", start_seq: 2), attempt("TRIAGE", id: "a2", start_seq: 4))
    assert_equal [false, [], [{"model" => "model-a", "state" => "failed"}], stamp(2), stamp(3)], timeline(failed)
    assert_equal [true, ["model-b"], [{"model" => "model-b", "state" => "running"}], stamp(4), nil], timeline(retried)
  end

  def test_a_record_written_before_times_and_models_were_kept_loads_with_nulls_and_empty_lists
    subject.checkpoint("calls", value: {"k1:r" => {"role" => "triage", "attempt" => "a1", "charge" => 0.5, "state" => "finished"}})
    old = {"events" => Array.new(3) { |index| {"seq" => index + 1, "e" => "node"} }, "attempts" => {"a1" => closed("TRIAGE", id: "a1", start_seq: 2)},
           "artifacts" => [], "manifests" => {}}
    assert_equal [false, [], [], nil, nil], timeline(row_for(view_of(old).snapshot, node: "TRIAGE")["attempts"].first)
  end

  def test_a_deterministic_stage_has_no_models
    reserve("a1", model: "model-a")
    worktree = attempts_of("WORKTREE", attempt("WORKTREE", id: "w1", start_seq: 2)).first
    assert_equal [true, [], []], worktree.values_at("active", "active_models", "model_history")
  end

  private

  def stamp(seq) = "2026-12-01T00:00:0#{seq}.000000Z"
  def timeline(row) = row.values_at("active", "active_models", "model_history", "started_at", "finished_at")

  def reserve(attempt, model:)
    request = Giraffe::Model::Request.new(role: "triage", attempt: attempt, unit: "main", inputs: {}, cwd: repo, writable: false)
    Giraffe::CallLedger.new(subject).reserve("key-#{attempt}", request: request, limit: 1.0, model: model)
  end

  def attempts_of(node, *rows)
    events = Array.new(5) { |index| {"seq" => index + 1, "e" => "node", "ts" => stamp(index + 1)} }
    state = {"events" => events, "attempts" => rows.to_h { |row| [row["attempt_id"], row] }, "artifacts" => [], "manifests" => {}}
    row_for(view_of(state).snapshot, node: node)["attempts"]
  end
end

# The observer pages 100 events, but an attempt's times come from every event the run recorded.
class AttemptTimelineObserverTest < Minitest::Test
  include ObserverRunFixture

  def test_an_attempt_older_than_the_event_page_keeps_its_times
    run = run_past_one_page
    observed = read(run.id)["run"]
    refute_includes observed["events"].map { |event| event["seq"] }, 2, "the start event is outside the latest page"
    triage = observed["nodes"].find { |node| node["id"] == "TRIAGE" }["attempts"].first
    assert_equal [logged(run, seq: 2), nil, true], triage.values_at("started_at", "finished_at", "active")
  end

  private def run_past_one_page
    run = start
    attempt = run.coordinator.start("TRIAGE").fetch("attempt_id")
    tasks = Array.new(110) { |index| {"e" => "task", "node" => "TRIAGE", "task_id" => index, "attempt_id" => attempt, "desc" => "step"} }
    run.tap { run.store.event_log.emit_many(run.path, run_id: run.id, session: run.state["session"], payloads: tasks) }
  end

  private def logged(run, seq:) = File.foreach(run.path).map { |line| JSON.parse(line) }.find { |event| event["seq"] == seq }.fetch("ts")
end
