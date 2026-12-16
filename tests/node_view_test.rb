# frozen_string_literal: true

require "minitest/autorun"
require "json"
require_relative "../lib/giraffe/node_view"

module NodeViewFixtures
  Progress = Giraffe::NodeView::Progress

  private

  def build_progress(run_status: "running", questions: [], state: default_state, projection: default_projection)
    Progress.new(run_status: run_status, questions: questions, state: state, projection: projection)
  end

  def default_state(attempts: [], artifacts: [], manifests: {})
    {"attempts" => attempts.to_h { |row| [row["attempt_id"], row] }, "artifacts" => artifacts, "manifests" => manifests}.compact
  end

  def default_projection(runnable: [], blocked: {}) = {"runnable" => runnable, "blocked" => blocked}

  def view(name = "BUILD", rules: {}, dependencies: [], progress: build_progress)
    Giraffe::NodeView.new(name, rules: rules, dependencies: dependencies, progress: progress)
  end

  def status(name = "BUILD", rules: {}, progress: build_progress) = view(name, rules: rules, progress: progress).to_h["status"]

  def attempt(node, id:, start_seq:, state: "open")
    {"attempt_id" => id, "node" => node, "iteration" => 1, "label" => "pg-#{node}", "state" => state, "start_seq" => start_seq}
  end

  def closed(node, id:, start_seq:)
    attempt(node, id: id, start_seq: start_seq, state: "closed").merge("done_seq" => start_seq + 1)
  end

  def result(state) = {"lease" => {}, "result" => {"state" => state}}

  def artifact(node, id:, status: "current")
    {"family" => "verification", "node" => node, "attempt_id" => "a-#{node}", "producer" => "giraffe-harness", "input_sha" => "0" * 40,
     "candidate_sha" => nil, "content_type" => "application/json", "wake_id" => nil, "perspective" => "author", "covered_outcomes" => [],
     "e" => "artifact", "artifact_id" => id, "content_ref" => "run.artifacts/#{id}.blob", "content_sha256" => "f" * 64, "content_bytes" => 12,
     "v" => 1, "seq" => 1, "status" => status}
  end

  def deep_freeze(value)
    value.each { |held| deep_freeze(held) } if value.is_a?(Array)
    value.each { |key, held| [key, held].each { |part| deep_freeze(part) } } if value.is_a?(Hash)
    value.freeze
  end
end

# One node's part of a run's graph view, built from the node's own rules and dependencies and from what the run
# has done. It needs no run, coordinator or store; GraphViewTest pins it again through the whole view.
class NodeViewStatusTest < Minitest::Test
  include NodeViewFixtures

  def test_progress_is_the_runs_status_and_questions_and_the_coordinators_state_and_projection
    assert_equal %i[run_status questions state projection], Progress.members
    assert_predicate build_progress, :frozen?
    assert_equal build_progress, build_progress
  end

  def test_a_node_with_no_attempt_is_runnable_retired_or_blocked
    assert_equal "blocked", status
    assert_equal "runnable", status(progress: build_progress(projection: default_projection(runnable: ["BUILD"])))
    assert_equal "runnable", status(progress: build_progress(projection: default_projection(runnable: %w[PLAN BUILD])))
    assert_equal "blocked", status(progress: build_progress(projection: default_projection(runnable: ["PLAN"])))
    assert_equal %w[retired runnable], retired_statuses
  end

  def test_an_open_attempt_is_active_unless_the_run_is_stopped_or_a_question_is_asked_of_it
    open = default_state(attempts: [attempt("BUILD", id: "a1", start_seq: 4)])
    assert_equal "active", status(progress: build_progress(state: open, projection: default_projection(runnable: ["BUILD"])))
    assert_equal %w[paused cancelled active], %w[paused cancelled waiting_for_answers].map { |run_status| status(progress: build_progress(state: open, run_status: run_status)) }
    assert_question_and_paused_statuses(open)
  end

  def test_a_closed_attempt_leaves_the_node_completed_or_failed_unless_the_node_can_run_again
    attempts = [closed("BUILD", id: "a1", start_seq: 4)]
    assert_completed_closed_statuses(attempts)
    assert_equal %w[failed failed], %w[failed mutation_violation].map { |state| status(progress: build_progress(state: default_state(attempts: attempts, manifests: {"a1" => result(state)}))) }
    assert_equal "runnable", status(progress: build_progress(state: default_state(attempts: attempts, manifests: {"a1" => result("failed")}), projection: default_projection(runnable: ["BUILD"])))
    assert_equal "completed", status(rules: {"retired" => true}, progress: build_progress(state: default_state(attempts: attempts)))
  end

  def test_the_newest_attempt_by_start_seq_decides_whatever_order_they_come_in
    older, newer = closed("BUILD", id: "a1", start_seq: 4), closed("BUILD", id: "a2", start_seq: 6)
    manifests = {"a1" => result("failed"), "a2" => result("completed")}
    assert_equal %w[completed completed], [[older, newer], [newer, older]].map { |list| status(progress: build_progress(state: default_state(attempts: list, manifests: manifests))) }
    assert_equal "active", status(progress: build_progress(state: default_state(attempts: [attempt("BUILD", id: "a3", start_seq: 8), newer, older])))
  end

  private

  def retired_statuses
    [status(rules: {"retired" => true}), status(rules: {"retired" => true}, progress: build_progress(projection: default_projection(runnable: ["BUILD"])))]
  end

  def assert_question_and_paused_statuses(open)
    assert_equal "waiting_for_answers", status(progress: build_progress(state: open, questions: [{"attempt_id" => "a1"}]))
    assert_equal "active", status(progress: build_progress(state: open, questions: [{"attempt_id" => "elsewhere"}]))
    assert_equal "paused", status(progress: build_progress(state: open, questions: [{"attempt_id" => "a1"}], run_status: "paused"))
    assert_equal "blocked", status(progress: build_progress(run_status: "paused")), "a node without an open attempt does not take the run's status"
  end

  def assert_completed_closed_statuses(attempts)
    [default_state(attempts: attempts), default_state(attempts: attempts, manifests: {"a1" => result("completed")}),
     default_state(attempts: attempts, manifests: {"a1" => {"lease" => {}, "result" => nil}}),
     default_state(attempts: attempts, manifests: nil)].each do |state|
      assert_equal "completed", status(progress: build_progress(state: state))
    end
  end
end

# Output shape, ordering, and immutability guarantees for NodeView#to_h.
class NodeViewSnapshotTest < Minitest::Test
  include NodeViewFixtures

  def test_it_is_the_nodes_id_status_dependencies_attempts_blocked_reasons_and_artifacts_in_that_order
    node = verify_node_view
    assert_equal JSON.pretty_generate(expected_verify_hash), JSON.pretty_generate(node.to_h)
    assert_equal JSON.pretty_generate(expected_verify_hash), JSON.pretty_generate(node.to_h), "asking twice gives the same answer"
  end

  def test_a_node_with_nothing_of_its_own_has_empty_lists_not_nulls
    expected = {"id" => "PLAN", "status" => "blocked", "dependencies" => %w[INVESTIGATE REPRODUCE], "attempts" => [], "blocked_reasons" => [], "artifacts" => []}
    state = default_state(attempts: [closed("BUILD", id: "b1", start_seq: 2)])
    assert_equal JSON.generate(expected), JSON.generate(view("PLAN", dependencies: %w[INVESTIGATE REPRODUCE], progress: build_progress(state: state)).to_h)
  end

  def test_it_reads_what_it_is_given_without_changing_any_of_it
    state = default_state(attempts: [closed("VERIFY", id: "a1", start_seq: 4), attempt("VERIFY", id: "a2", start_seq: 6)],
                          artifacts: [artifact("VERIFY", id: "x1")], manifests: {"a1" => result("failed")})
    given = build_progress(state: state, questions: [{"attempt_id" => "a2"}], projection: default_projection(runnable: ["PLAN"], blocked: {"VERIFY" => ["waiting"]}))
    frozen = Progress.new(**given.to_h.transform_values { |held| deep_freeze(held) })
    assert_equal "waiting_for_answers", Giraffe::NodeView.new("VERIFY", rules: deep_freeze({"retired" => false}), dependencies: deep_freeze(["BUILD"]), progress: frozen).to_h["status"]
  end

  private

  def verify_node_view
    attempts = [attempt("VERIFY", id: "a2", start_seq: 6).merge("iteration" => 2, "lease_id" => "l2"),
                closed("VERIFY", id: "a1", start_seq: 4).merge("lease_id" => "l1"), closed("BUILD", id: "b1", start_seq: 2)]
    progress = build_progress(state: default_state(attempts: attempts, artifacts: verify_artifacts),
                              projection: default_projection(blocked: {"VERIFY" => ["VERIFY already has an open attempt"], "PLAN" => ["no"]}))
    view("VERIFY", dependencies: ["BUILD"], progress: progress)
  end

  def verify_artifacts
    [artifact("BUILD", id: "x1"), artifact("VERIFY", id: "x2").merge("candidate_sha" => "c" * 40, "perspective" => "auditor", "covered_outcomes" => ["outcome:greeting"]),
     artifact("VERIFY", id: "x3", status: "superseded"), artifact("PUBLISH", id: "x4")]
  end

  def expected_verify_hash
    {"id" => "VERIFY", "status" => "active", "dependencies" => ["BUILD"], "blocked_reasons" => ["VERIFY already has an open attempt"],
     "attempts" => [{"attempt_id" => "a1", "iteration" => 1, "state" => "closed", "start_seq" => 4, "done_seq" => 5},
                    {"attempt_id" => "a2", "iteration" => 2, "state" => "open", "start_seq" => 6}],
     "artifacts" => expected_verify_artifacts}.slice("id", "status", "dependencies", "attempts", "blocked_reasons", "artifacts")
  end

  def expected_verify_artifacts
    [{"artifact_id" => "x2", "family" => "verification", "candidate_sha" => "c" * 40, "status" => "current", "perspective" => "auditor",
      "content_sha256" => "f" * 64, "covered_outcomes" => ["outcome:greeting"], "stale" => false},
     {"artifact_id" => "x3", "family" => "verification", "candidate_sha" => nil, "status" => "superseded", "perspective" => "author",
      "content_sha256" => "f" * 64, "covered_outcomes" => [], "stale" => true}]
  end
end
