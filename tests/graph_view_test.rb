# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require_relative "support/workflow_graph_view_helpers"

# Node status transitions derived by GraphView from attempts, manifests, questions, and run state.
class GraphViewNodeStatusTest < Minitest::Test
  include WorkflowGraphViewSupport::Fixtures

  def test_a_node_nobody_started_is_runnable_when_the_projection_says_so_and_otherwise_blocked_or_retired
    assert_equal "blocked", status_of("BUILD")
    assert_equal "runnable", status_of("BUILD", runnable: ["BUILD"])
    assert_equal "retired", status_of("SELF-REVIEW")
    assert_equal "runnable", status_of("SELF-REVIEW", runnable: ["SELF-REVIEW"]), "runnable outranks retired"
  end

  def test_an_open_attempt_makes_its_node_active_whatever_else_the_projection_says
    assert_equal "active", status_of("BUILD", attempts: [attempt("BUILD", id: "a1", start_seq: 4)])
    assert_equal "active", status_of("BUILD", attempts: [attempt("BUILD", id: "a1", start_seq: 4)], runnable: ["BUILD"])
    assert_equal "active", status_of("SELF-REVIEW", attempts: [attempt("SELF-REVIEW", id: "a2", start_seq: 5)])
  end

  def test_an_open_attempt_shows_the_run_status_only_when_the_run_is_paused_or_cancelled
    %w[paused cancelled].each { |status| assert_stopped_open_attempt(status) }
    %w[running waiting_for_answers draft_pr].each { |status| assert_active_open_attempt(status) }
  end

  def test_an_open_attempt_with_a_question_of_its_own_waits_for_answers
    subject.update(status: "waiting_for_answers", questions: asking("a1"))
    assert_equal "waiting_for_answers", status_of("BUILD", attempts: [attempt("BUILD", id: "a1", start_seq: 4)])
    assert_equal "active", status_of("BUILD", attempts: [attempt("BUILD", id: "a9", start_seq: 4)]), "a question about another attempt is not this node's"
    subject.update(status: "paused")
    assert_equal "paused", status_of("BUILD", attempts: [attempt("BUILD", id: "a1", start_seq: 4)]), "a stopped run outranks a question"
  end

  def test_a_node_whose_newest_attempt_closed_is_completed_unless_that_attempt_failed
    attempts = [closed("VERIFY", id: "a1", start_seq: 4)]
    assert_completed_manifests(attempts)
    assert_equal "failed", status_of("VERIFY", attempts: attempts, manifests: {"a1" => manifest("failed")})
    assert_equal "failed", status_of("VERIFY", attempts: attempts, manifests: {"a1" => manifest("mutation_violation")})
    assert_equal "completed", status_of("SELF-REVIEW", attempts: [closed("SELF-REVIEW", id: "a3", start_seq: 4)]), "retired only describes a node nobody ran"
  end

  def test_a_state_without_manifests_leaves_a_closed_node_completed
    state = state_of(attempts: [closed("VERIFY", id: "a1", start_seq: 4)]).tap { |held| held.delete("manifests") }
    assert_equal "completed", row_for(view_of(state).snapshot, node: "VERIFY")["status"]
  end

  def test_a_closed_node_the_projection_makes_runnable_again_is_runnable
    attempts = [closed("VERIFY", id: "a1", start_seq: 4)]
    assert_equal "runnable", status_of("VERIFY", attempts: attempts, runnable: ["VERIFY"], manifests: {"a1" => manifest("failed")})
  end

  def test_the_newest_attempt_by_start_seq_decides_not_the_order_they_are_listed_in
    older, newer = closed("VERIFY", id: "a1", start_seq: 4), attempt("VERIFY", id: "a2", start_seq: 6)
    assert_equal %w[active active], [[newer, older], [older, newer]].map { |list| status_of("VERIFY", attempts: list) }
    finished = closed("VERIFY", id: "a2", start_seq: 6)
    assert_equal "completed", status_of("VERIFY", attempts: [finished, older], manifests: {"a1" => manifest("failed"), "a2" => manifest("completed")})
    assert_equal "failed", status_of("VERIFY", attempts: [older, finished], manifests: {"a1" => manifest("completed"), "a2" => manifest("failed")})
  end

  private

  def assert_stopped_open_attempt(status)
    subject.update(status: status)
    assert_equal status, status_of("BUILD", attempts: [attempt("BUILD", id: "a1", start_seq: 4)])
    assert_equal "blocked", status_of("PLAN"), "a node without an open attempt keeps its own status"
  end

  def assert_active_open_attempt(status)
    subject.update(status: status)
    assert_equal "active", status_of("BUILD", attempts: [attempt("BUILD", id: "a1", start_seq: 4)], runnable: [])
  end

  def assert_completed_manifests(attempts)
    [{}, {"a1" => manifest("completed")}, {"a1" => manifest("something_else")}, {"a1" => {"lease" => {}, "result" => nil}}].each do |manifests|
      assert_equal "completed", status_of("VERIFY", attempts: attempts, manifests: manifests)
    end
  end
end

# Node row field filtering, run_state / reason annotations, review_evidence, and custom workflow scoping.
class GraphViewRowFieldsTest < Minitest::Test
  include WorkflowGraphViewSupport::Fixtures

  def test_a_node_lists_its_attempts_oldest_first_with_only_the_published_fields_and_its_artifacts_with_theirs
    snapshot = view_of(state_of(attempts: ordered_attempts, artifacts: ordered_artifacts), "blocked" => {"VERIFY" => ["VERIFY already has an open attempt"]}).snapshot
    assert_same_json expected_verify_row, actual: row_for(snapshot, node: "VERIFY")
    assert_same_json quiet_row("PLAN"), actual: row_for(snapshot, node: "PLAN"), message: "a node with nothing of its own has empty lists, not nulls"
    assert_equal %w[b1], row_for(snapshot, node: "BUILD")["attempts"].map { |held| held["attempt_id"] }
  end

  def test_every_row_says_whether_it_is_running_pending_out_of_scope_or_skipped_and_why
    candidate = "c" * 40
    subject.checkpoint_entry("skipped_steps", key: "VALIDATE", value: {"rule" => "validate_named", "reason" => "no proof command named", "candidate_sha" => candidate})
    snapshot = skipped_snapshot(candidate)
    assert_row_states(snapshot)
    assert_review_evidence(snapshot, candidate: candidate)
  end

  def test_a_custom_workflow_keeps_the_rest_of_the_graph_visible_with_scope_reasons
    library = Giraffe::Workflows::Library.new(config)
    %w[VERIFY PUBLISH].each { |finish| assert_scoped_finish(finish, library: library) }
  end

  private

  def ordered_attempts
    [attempt("VERIFY", id: "a2", start_seq: 6).merge("iteration" => 2, "lease_id" => "l2"),
     closed("VERIFY", id: "a1", start_seq: 4).merge("lease_id" => "l1"), closed("BUILD", id: "b1", start_seq: 2)]
  end

  def ordered_artifacts
    [artifact("BUILD", id: "x1"), artifact("VERIFY", id: "x2").merge("candidate_sha" => "c" * 40, "perspective" => "auditor", "covered_outcomes" => ["outcome:greeting"]),
     artifact("VERIFY", id: "x3").merge("status" => "superseded"), artifact("PUBLISH", id: "x4")]
  end

  def expected_verify_row
    {"id" => "VERIFY", "status" => "active", "dependencies" => ["BUILD"], "attempts" => expected_verify_attempts,
     "blocked_reasons" => ["VERIFY already has an open attempt"], "artifacts" => expected_verify_artifacts,
     "run_state" => "running", "reason" => "attempt in progress"}
  end

  def expected_verify_attempts
    untimed = {"started_at" => nil, "finished_at" => nil}
    [{"attempt_id" => "a1", "iteration" => 1, "state" => "closed", "start_seq" => 4, "done_seq" => 5, **untimed, "active" => false, "active_models" => [], "model_history" => []},
     {"attempt_id" => "a2", "iteration" => 2, "state" => "open", "start_seq" => 6, **untimed, "active" => true, "active_models" => [], "model_history" => []}]
  end

  def expected_verify_artifacts
    [{"artifact_id" => "x2", "family" => "verification", "candidate_sha" => "c" * 40, "status" => "current", "perspective" => "auditor",
      "content_sha256" => "f" * 64, "covered_outcomes" => ["outcome:greeting"], "stale" => false},
     {"artifact_id" => "x3", "family" => "verification", "candidate_sha" => nil, "status" => "superseded", "perspective" => "author",
      "content_sha256" => "f" * 64, "covered_outcomes" => [], "stale" => true}]
  end

  def skipped_snapshot(candidate)
    held = [artifact("BUILD", id: "r1", family: "self_review").merge("candidate_sha" => "d" * 40),
            artifact("BUILD", id: "r2", family: "self_review").merge("candidate_sha" => candidate)]
    view_of(state_of(attempts: [attempt("VERIFY", id: "a1", start_seq: 4)], artifacts: held), "current_candidate" => candidate, "runnable" => ["PLAN"]).snapshot
  end

  def assert_row_states(snapshot)
    assert_equal ["running", "attempt in progress"], row_for(snapshot, node: "VERIFY").values_at("run_state", "reason")
    assert_equal ["pending", "ready for the runner"], row_for(snapshot, node: "PLAN").values_at("run_state", "reason")
    assert_equal "pending", row_for(snapshot, node: "CI-WATCH")["run_state"]
    assert_equal ["skipped", "no proof command named", "skipped"], row_for(snapshot, node: "VALIDATE").values_at("run_state", "reason", "status")
    assert_equal [nil, true], row_for(snapshot, node: "SELF-REVIEW").values_at("run_state", "retired")
  end

  def assert_review_evidence(snapshot, candidate:)
    assert_empty snapshot["nodes"].select { |held| held["id"] == "SELF-REVIEW" && %w[pending out_of_scope].include?(held["run_state"]) }
    evidence = row_for(snapshot, node: "BUILD")["review_evidence"]
    assert_equal ["d" * 40, candidate], evidence.map { |item| item["candidate_sha"] }
    assert_equal [true, false], evidence.map { |item| item["stale"] }
  end

  def assert_scoped_finish(finish, library:)
    plan = library.validate("id" => "shorter", "parent" => "default", "scope" => "personal", "name" => "Shorter run", "version" => 0, "finish" => finish, "nodes" => [], "settings" => {})
    snapshot = Giraffe::GraphView.new(Giraffe::Run.start(config.pinned(plan), ticket: subject.state.fetch("ticket"))).snapshot
    remaining = snapshot["nodes"].select { |step| step["run_state"] == "out_of_scope" }
    assert_equal Giraffe::Workflows::Contract::STAGES.drop_while { |id| id != finish }.drop(1), remaining.map { |step| step["id"] }
    assert remaining.all? { |step| step["reason"].include?("this run ends before #{step['id']}") }
  end
end

# A REPRODUCE row reads Skipped when the reproduction did not apply, while the coordinator still counts it as done.
class GraphViewReproduceRowTest < Minitest::Test
  include WorkflowGraphViewSupport::Fixtures

  REASON = "Ticket triage identifies a feature, not a reported defect."

  def test_a_not_applicable_reproduction_row_is_skipped_with_its_reason
    reproduce("status" => "not_applicable", "base_sha" => base_sha, "reason" => REASON)
    row = row_for(Giraffe::GraphView.new(subject).snapshot, node: "REPRODUCE")
    assert_equal ["skipped", REASON, "completed"], row.values_at("run_state", "reason", "status")
    assert_equal({"rule" => "not_applicable", "reason" => REASON}, row["skip"])
  end

  def test_the_panel_reads_the_not_applicable_row_as_skipped_with_its_reason
    skip "node is unavailable" unless system("node", "--version", out: File::NULL, err: File::NULL)
    reproduce("status" => "not_applicable", "base_sha" => base_sha, "reason" => REASON)
    row = row_for(Giraffe::GraphView.new(subject).snapshot, node: "REPRODUCE")
    assert_equal ["Skipped", REASON], panel_reading(row)
  end

  def test_a_reproduction_that_ran_stays_completed
    reproduce("status" => "not_reproduced", "base_sha" => base_sha, "steps" => ["Open the page"], "expected" => "A greeting", "observed" => "A greeting",
              "evidence" => [{"command" => "run", "excerpt" => "ok"}], "reason" => "It works.")
    row = row_for(Giraffe::GraphView.new(subject).snapshot, node: "REPRODUCE")
    assert_equal "completed", row["run_state"]
    refute row.key?("skip")
  end

  def test_downstream_steps_stay_satisfied_and_the_report_is_unchanged
    report = {"status" => "not_applicable", "base_sha" => base_sha, "reason" => REASON}
    reproduce(report)
    snapshot = Giraffe::GraphView.new(subject).snapshot
    assert_equal ["runnable", []], [row_for(snapshot, node: "PLAN")["status"], row_for(snapshot, node: "PLAN")["blocked_reasons"].grep(/REPRODUCE/)]
    assert_equal report, JSON.parse(File.binread(File.join(subject.directory, stored_ref)))
  end

  private

  def panel_reading(row)
    model = File.expand_path("../plugins/giraffe/panel/model.mjs", __dir__)
    script = "import {stateOf,states} from #{model.to_json}; const s=stateOf(JSON.parse(process.argv[1]),{steps:['REPRODUCE']}); console.log(JSON.stringify([states[s.state],s.reason]))"
    out, status = Open3.capture2("node", "--input-type=module", "-e", script, JSON.generate(row))
    assert status.success?, "node failed"
    JSON.parse(out)
  end

  def tree = File.join(tmp, "worktree")

  def git(*args)
    out, status = Open3.capture2e("git", "-C", tree, "-c", "user.name=t", "-c", "user.email=t@example.invalid", *args)
    raise out unless status.success?
    out.strip
  end

  def base_sha
    @base_sha ||= init_tree && git("rev-parse", "HEAD")
  end

  def init_tree
    FileUtils.mkdir_p(tree)
    git("init", "-q")
    File.write(File.join(tree, "README.md"), "x\n")
    git("add", ".")
    git("commit", "-q", "-m", "base")
  end

  def stored_ref
    subject.coordinator.snapshot.fetch("artifacts").find { |item| item["family"] == "repro_report" }.fetch("content_ref")
  end

  def finish(node, family:, content:, **options)
    id = subject.coordinator.start(node, **options).fetch("attempt_id")
    meta = {"family" => family, "node" => node, "attempt_id" => id, "producer" => "giraffe-harness", "input_sha" => base_sha, "candidate_sha" => nil,
            "content_type" => "application/json", "wake_id" => nil, "perspective" => "author", "covered_outcomes" => []}
    subject.coordinator.put_artifact(meta, content: JSON.generate(content))
    subject.coordinator.complete(node, attempt_id: id)
  end

  def reproduce(report)
    finish("TRIAGE", family: "triage_brief", content: GraphViewTriageCompleter.new(subject).brief)
    finish("WORKTREE", family: "worktree_manifest", content: {"branch" => "codex/giraffe-#{subject.id}", "base_sha" => base_sha})
    reports = %w[ticket prior_art codebase].to_h { |name| [name, {"questions" => [], "summary" => "Read #{name}", "findings" => []}] }
    finish("INVESTIGATE", family: "investigation_report", content: {"reports" => reports})
    finish("REPRODUCE", family: "repro_report", content: report, worktree: tree)
  end
end

# Default repository workflows with skips or removals project cleanly and expose declared skips before execution.
class GraphViewDeclaredSkipAndRemovedTest < Minitest::Test
  include WorkflowGraphViewSupport::Fixtures

  def test_default_repository_workflow_projects_removed_stages_and_declared_skips_immediately
    policy = {"removed" => ["REPRODUCE"], "skips" => [{"node" => "REVIEW-APP", "reason" => "No UI"}, {"node" => "DESC-SYNC", "reason" => "Manual"}]}
    snapshot = Giraffe::GraphView.new(default_run(policy)).snapshot
    assert_removed_and_bridged(snapshot)
    assert_declared_skips(snapshot)
  end

  def test_downstream_nodes_never_list_removed_or_skipped_stages_in_blocked_reasons
    run = default_run("finish" => "DONE", "removed" => ["REPRODUCE"], "skips" => [{"node" => "REVIEW-APP", "reason" => "No UI"}])
    blocked = {"PLAN" => ["dependency REPRODUCE is incomplete", "dependency INVESTIGATE is incomplete"],
               "DESC-SYNC" => ["Waiting for REVIEW-APP + CI-WATCH"], "REPRODUCE" => ["dependency INVESTIGATE is incomplete"]}
    assert_sanitized_downstream(view_of_run(run, blocked: blocked).snapshot)
  end

  private

  def default_run(policy)
    cfg = Giraffe::Config.new(config.data.merge("workflow" => policy), resolved: true)
    Giraffe::Run.start(cfg.pinned(Giraffe::Workflows::Library.new(cfg).resolve), ticket: subject.state.fetch("ticket"))
  end

  def assert_removed_and_bridged(snapshot)
    removed = row_for(snapshot, node: "REPRODUCE")
    assert_equal ["out_of_scope", "out_of_scope", "REPRODUCE was removed from this workflow", []],
                 removed.values_at("status", "run_state", "reason", "blocked_reasons")
    assert_equal %w[INVESTIGATE WORKTREE], row_for(snapshot, node: "PLAN")["dependencies"].sort
    assert_equal "default", snapshot.dig("workflow", "id")
  end

  def assert_declared_skips(snapshot)
    assert_equal ["skipped", "skipped", "No UI", []], row_for(snapshot, node: "REVIEW-APP").values_at("status", "run_state", "reason", "blocked_reasons")
    assert_equal ["skipped", "skipped", "Manual", []], row_for(snapshot, node: "DESC-SYNC").values_at("status", "run_state", "reason", "blocked_reasons")
    assert_equal %w[DESC-SYNC REVIEW-APP], snapshot["skips"].map { |row| row["node"] }.sort
  end

  def view_of_run(run, blocked:)
    fake_view = {"state" => state_of, "projection" => {"current_candidate" => nil, "terminal" => false, "runnable" => [], "blocked" => blocked, "validation_error" => nil}}
    coordinator = Object.new.tap { |c| c.define_singleton_method(:read_view) { fake_view }; c.define_singleton_method(:policy) { WorkflowGraphViewSupport::POLICY } }
    Giraffe::GraphView.new(WorkflowGraphViewSupport::RunStandIn.new(run, coordinator: coordinator))
  end

  def assert_sanitized_downstream(snapshot)
    assert_equal ["out_of_scope", "out_of_scope", []], row_for(snapshot, node: "REPRODUCE").values_at("status", "run_state", "blocked_reasons")
    assert_equal ["dependency INVESTIGATE is incomplete"], row_for(snapshot, node: "PLAN")["blocked_reasons"]
    assert_equal ["Waiting for CI-WATCH"], row_for(snapshot, node: "DESC-SYNC")["blocked_reasons"]
  end
end

# Snapshot key order, validation errors, definition digest, and policy node ordering.
class GraphViewSnapshotDefinitionTest < Minitest::Test
  include WorkflowGraphViewSupport::Fixtures

  def test_the_snapshot_publishes_the_run_the_graph_and_the_projection_in_the_published_order
    subject.update(status: "paused", error: "VERIFY failed", questions: asking("a1"))
    sync = {"mode" => "mirrored", "synced" => true, "revision" => 2, "event_seq" => 3}
    File.write(Giraffe::LocalStore.sibling(subject.path, ".sync.json"), JSON.generate(sync))
    snapshot = view_of(state_of(events: 3), "current_candidate" => "c" * 40, "terminal" => true, "validation_error" => "a gate is open").snapshot
    assert_same_json expected_published_snapshot(sync), actual: snapshot
  end

  def test_a_projection_without_a_validation_error_publishes_null_and_one_with_it_blocks_every_node
    assert_nil view_of.snapshot.fetch("validation_error")
    reason = "coordinator policy nodes do not match execution graph"
    snapshot = view_of(state_of, "runnable" => [], "blocked" => WorkflowGraphViewSupport::NODES.to_h { |name| [name, [reason]] }, "validation_error" => reason).snapshot
    assert_equal reason, snapshot["validation_error"]
    assert_same_json WorkflowGraphViewSupport::NODES.map { |name| quiet_row(name, blocked_reasons: [reason]) }, actual: snapshot["nodes"]
  end

  def test_the_definition_is_the_policy_nodes_with_the_contract_dependencies_and_edges_and_its_version_is_their_digest
    snapshot = view_of.snapshot
    assert_equal %w[nodes dependencies legal_edges], snapshot["definition"].keys
    assert_equal JSON.generate(definition), JSON.generate(snapshot["definition"])
    assert_equal Digest::SHA256.hexdigest(JSON.generate(definition)), snapshot["graph_version"]
    assert_match(/\A\h{64}\z/, snapshot["graph_version"])
  end

  def test_the_policy_decides_which_nodes_there_are_and_in_what_order
    policy = WorkflowGraphViewSupport::POLICY.merge("nodes" => WorkflowGraphViewSupport::POLICY["nodes"].to_a.reverse.to_h)
    snapshot = view_of(state_of, policy: policy).snapshot
    assert_equal [WorkflowGraphViewSupport::NODES.reverse, WorkflowGraphViewSupport::NODES.reverse], [snapshot["nodes"].map { |held| held["id"] }, snapshot["definition"]["nodes"].keys]
    refute_equal view_of.snapshot["graph_version"], snapshot["graph_version"]
    assert_equal Digest::SHA256.hexdigest(JSON.generate(definition.merge("nodes" => policy["nodes"]))), snapshot["graph_version"]
  end

  def test_a_policy_node_the_contract_does_not_declare_is_an_error_not_a_node_without_dependencies
    policy = WorkflowGraphViewSupport::POLICY.merge("nodes" => WorkflowGraphViewSupport::POLICY["nodes"].merge("EXTRA" => {"inputs" => [], "outputs" => []}))
    error = assert_raises(KeyError) { view_of(state_of, policy: policy).snapshot }
    assert_includes error.message, "EXTRA"
  end

  private

  def expected_published_snapshot(sync)
    {"schema_version" => 1, "run_id" => subject.id, "revision" => subject.state["revision"], "cursor" => 3, "status" => "paused",
     "graph_version" => Digest::SHA256.hexdigest(JSON.generate(definition)), "definition" => definition, "candidate_sha" => "c" * 40,
     "terminal" => true, "nodes" => WorkflowGraphViewSupport::NODES.map { |name| quiet_row(name) }, "validation_error" => "a gate is open",
     "questions" => asking("a1"), "error" => "VERIFY failed", "storage" => sync, "commands" => WorkflowGraphViewSupport::COMMANDS + ["sync"],
     "graph_editing" => false, "pr_mismatch" => nil, "retries" => [], "skips" => []}
  end
end

class GraphViewTriageCompleter
  def initialize(subject) = (@subject = subject)

  def brief
    clauses = %w[outcome:greeting constraint:input]
    {"questions" => [], "summary" => "A requested greeting change", "ui" => false, "bug" => false, "ticket" => subject.state["ticket"], "outcome_register" => {
      "why" => "People need the requested greeting.", "actors" => [{"id" => "actor:user", "situation" => "A person reading a greeting."}],
      "positive_postconditions" => [{"id" => clauses[0], "statement" => "People see the requested greeting."}],
      "negative_face" => [{"id" => clauses[1], "statement" => "Existing input remains readable."}], "declared_gaps" => []}}
  end

  def complete
    attempt_id = subject.coordinator.start("TRIAGE").fetch("attempt_id")
    saved = subject.coordinator.put_artifact(meta(attempt_id), content: JSON.generate(brief))
    subject.coordinator.complete("TRIAGE", attempt_id: attempt_id)
    [attempt_id, saved.fetch("artifact_id")]
  end

  private

  attr_reader :subject

  def meta(attempt_id)
    {"family" => "triage_brief", "node" => "TRIAGE", "attempt_id" => attempt_id, "producer" => "giraffe-harness", "input_sha" => "0" * 40,
     "candidate_sha" => nil, "content_type" => "application/json", "wake_id" => nil, "perspective" => "author", "covered_outcomes" => []}
  end
end

# End-to-end GraphView snapshots and event cursors against a real run and coordinator.
class GraphViewLiveTest < Minitest::Test
  include WorkflowGraphViewSupport::Fixtures

  def test_a_fresh_run_has_its_first_node_runnable_and_the_rest_blocked_or_retired
    snapshot = Giraffe::GraphView.new(subject).snapshot
    assert_same_json expected_snapshot(statuses: {"TRIAGE" => "runnable"}), actual: snapshot
    assert_equal [1, 1, "running"], snapshot.values_at("revision", "cursor", "status")
  end

  def test_an_attempt_in_progress_is_active_then_waiting_then_paused_then_cancelled
    id = subject.coordinator.start("TRIAGE").fetch("attempt_id")
    running = [{"attempt_id" => id, "iteration" => 1, "state" => "open", "start_seq" => 2, "started_at" => logged_ts(2), "finished_at" => nil}]
    view = Giraffe::GraphView.new(subject)
    assert_lifecycle_statuses(view, attempt_id: id, running: running)
    assert_equal ["cancelled", "Cancellation requested by the operator"], view.snapshot.values_at("status", "error")
  end

  def test_a_completed_node_shows_its_closed_attempt_and_artifact_and_unlocks_what_depends_on_it
    attempt_id, artifact_id = complete_triage
    done = with_activity([{"attempt_id" => attempt_id, "iteration" => 1, "state" => "closed", "start_seq" => 2, "done_seq" => 3, "started_at" => logged_ts(2), "finished_at" => logged_ts(3)}], active: false)
    snapshot = Giraffe::GraphView.new(subject).snapshot
    assert_same_json expected_snapshot(statuses: {"TRIAGE" => "completed", "INVESTIGATE" => "runnable", "WORKTREE" => "runnable"}, attempts: {"TRIAGE" => done}, artifacts: {"TRIAGE" => [triage_artifact_row(artifact_id)]}), actual: snapshot
    assert_equal 3, snapshot["cursor"]
  end

  def test_events_return_the_log_after_a_cursor_with_the_cursor_they_reached
    complete_triage
    logged = File.readlines(subject.path).map { |line| JSON.parse(line) }
    view = Giraffe::GraphView.new(subject)
    [0, 1, 2, logged.length].each { |after| assert_events_after(view, logged: logged, after: after) }
    assert_equal [3, JSON.pretty_generate(view.events(after: 0))], [logged.length, JSON.pretty_generate(view.events)]
  end

  def test_events_come_from_the_coordinators_snapshot_of_the_log_which_has_been_validated
    expected = {"schema_version" => 1, "run_id" => subject.id, "revision" => subject.state["revision"], "after" => 1, "cursor" => 3,
                "events" => [{"seq" => 2}, {"seq" => 3}]}
    assert_same_json expected, actual: view_of(state_of(events: 3)).events(after: 1)
  end

  def test_events_refuse_a_cursor_that_is_not_a_nonnegative_integer_or_is_ahead_of_the_run
    view = Giraffe::GraphView.new(subject)
    [-1, 1.5, "1", nil, :one].each { |after| assert_invalid_cursor(view, after: after) }
    error = assert_raises(Giraffe::Error) { view.events(after: 2) }
    assert_equal [Giraffe::Error, "event cursor is ahead of the run"], [error.class, error.message]
    assert_empty view.events(after: 1)["events"], "a cursor at the end of the log is not ahead of it"
  end

  private

  def complete_triage = GraphViewTriageCompleter.new(subject).complete
  def triage_brief = GraphViewTriageCompleter.new(subject).brief

  def logged_ts(seq) = File.foreach(subject.path).map { |line| JSON.parse(line) }.find { |event| event["seq"] == seq }.fetch("ts")

  # Only a running run's open attempt is active. Cancelling leaves the attempt open with no done event, so it stops
  # being active and keeps no finish time.
  def with_activity(rows, active:) = rows.map { |row| row.merge("active" => active, "active_models" => [], "model_history" => []) }

  def assert_lifecycle_statuses(view, attempt_id:, running:)
    assert_same_json expected_snapshot(statuses: {"TRIAGE" => "active"}, attempts: {"TRIAGE" => with_activity(running, active: true)}), actual: view.snapshot
    stopped = with_activity(running, active: false)
    assert_transition(view, running: stopped, status: "waiting_for_answers") { subject.update(status: "waiting_for_answers", questions: asking(attempt_id)) }
    assert_transition(view, running: stopped, status: "paused") { subject.update(status: "paused") }
    assert_transition(view, running: stopped, status: "cancelled") { subject.cancel }
  end

  def assert_transition(view, running:, status:)
    yield
    assert_same_json expected_snapshot(statuses: {"TRIAGE" => status}, attempts: {"TRIAGE" => running}), actual: view.snapshot
  end

  def triage_artifact_row(artifact_id)
    {"artifact_id" => artifact_id, "family" => "triage_brief", "candidate_sha" => nil, "status" => "current", "perspective" => "author",
     "content_sha256" => Digest::SHA256.hexdigest(JSON.generate(triage_brief)), "covered_outcomes" => [], "stale" => false}
  end

  def assert_events_after(view, logged:, after:)
    expected = {"schema_version" => 1, "run_id" => subject.id, "revision" => subject.state["revision"], "after" => after, "cursor" => logged.length, "events" => logged.drop(after)}
    assert_same_json expected, actual: view.events(after: after), message: "after #{after}"
  end

  def assert_invalid_cursor(view, after:)
    error = assert_raises(Giraffe::Error, "after #{after.inspect}") { view.events(after: after) }
    assert_equal [Giraffe::Error, "event cursor must be a nonnegative integer"], [error.class, error.message]
  end

  def expected_snapshot(statuses: {}, attempts: {}, artifacts: {})
    view = subject.coordinator.read_view
    nodes = expected_nodes(statuses: statuses, attempts: attempts, artifacts: artifacts, reasons: view["projection"]["blocked"])
    snapshot_envelope(view["projection"], nodes: nodes)
  end

  def snapshot_envelope(projection, nodes:)
    {"schema_version" => 1, "run_id" => subject.id, "revision" => subject.state["revision"], "cursor" => File.foreach(subject.path).count,
     "status" => subject.state["status"], "graph_version" => Digest::SHA256.hexdigest(JSON.generate(definition)), "definition" => definition,
     "candidate_sha" => projection["current_candidate"], "terminal" => projection["terminal"], "nodes" => nodes, "validation_error" => nil,
     "questions" => subject.state["questions"], "error" => subject.state["error"], "storage" => {"mode" => "local", "synced" => false},
     "commands" => WorkflowGraphViewSupport::COMMANDS, "graph_editing" => false, "pr_mismatch" => nil, "retries" => [], "skips" => []}
  end

  def expected_nodes(statuses:, attempts:, artifacts:, reasons:)
    WorkflowGraphViewSupport::NODES.map do |name|
      quiet_row(name, status: statuses[name], attempts: attempts.fetch(name, []), blocked_reasons: reasons.fetch(name, []), artifacts: artifacts.fetch(name, []))
    end
  end
end

# CLI graph, status, events commands and local vs mirrored command list.
class GraphViewCliTest < Minitest::Test
  include WorkflowGraphViewSupport::Fixtures

  def test_the_graph_command_prints_the_snapshot_as_pretty_json
    complete_triage
    printed = Giraffe::GraphView.new(Giraffe::Run.load(subject.path)).snapshot
    assert_equal [JSON.pretty_generate(printed) + "\n", "", 0], cli("graph", subject.path)
    assert_equal "completed", row_for(printed, node: "TRIAGE")["status"], "the printed run is not an empty one"
  end

  def test_the_status_command_wraps_the_snapshot_with_the_runs_own_fields
    subject.update(status: "paused", error: "VERIFY failed", questions: asking("a1"))
    graph = Giraffe::GraphView.new(Giraffe::Run.load(subject.path)).snapshot
    printed = {"path" => subject.path, "status" => "paused", "questions" => asking("a1"), "error" => "VERIFY failed", "cancel_requested" => false, "graph" => graph, "sync" => graph["storage"]}
    assert_equal [JSON.pretty_generate(printed) + "\n", "", 0], cli("status", subject.path)
    assert_equal({"mode" => "local", "synced" => false}, graph["storage"])
  end

  def test_the_events_command_prints_events_after_a_cursor_and_the_first_error_as_one_json_line
    complete_triage
    view = Giraffe::GraphView.new(Giraffe::Run.load(subject.path))
    assert_equal [JSON.pretty_generate(view.events) + "\n", "", 0], cli("events", subject.path)
    assert_equal [JSON.pretty_generate(view.events(after: 2)) + "\n", "", 0], cli("events", subject.path, "--after", "2")
    assert_events_cli_errors
  end

  def test_local_mode_omits_sync_while_mirrored_mode_includes_sync
    assert_equal %w[answer resume cancel], Giraffe::GraphView.new(subject).snapshot.fetch("commands")
    mirrored_store = Object.new.tap { |store| store.define_singleton_method(:sync_status) { {"mode" => "mirrored", "synced" => true} } }
    mirrored = WorkflowGraphViewSupport::RunStandIn.new(subject, store: mirrored_store)
    assert_equal %w[answer resume cancel sync], Giraffe::GraphView.new(mirrored).snapshot.fetch("commands")
  end

  def test_cli_read_commands_accept_run_id_with_config_and_require_config_for_bare_id
    config_path = write_cli_config
    %w[status graph events].each { |cmd| assert_cli_by_run_id(cmd, config_path: config_path) }
    # Outside a Git checkout there is no configuration to discover.
    _out, err, status = Dir.mktmpdir { |dir| Dir.chdir(dir) { cli("status", subject.id) } }
    assert_equal 1, status
    assert_includes err, "--config is required"
  end

  private

  def complete_triage = GraphViewTriageCompleter.new(subject).complete

  def assert_events_cli_errors
    assert_equal ["", JSON.generate("path" => subject.path, "error" => "event cursor is ahead of the run") + "\n", 1], cli("events", subject.path, "--after", "4")
    assert_equal ["", JSON.generate("path" => subject.path, "error" => "event cursor must be a nonnegative integer") + "\n", 1], cli("events", subject.path, "--after", "-1")
  end

  def write_cli_config
    File.join(tmp, "giraffe.json").tap do |path|
      File.write(path, JSON.generate("repo" => repo, "runs_dir" => File.join(tmp, "runs"), "github_repo" => "example/app",
                                     "store" => "local", "runner" => "scripted", "checks" => [["true"]], "spec_command" => ["ruby", "{spec}"], "profiles" => {}))
    end
  end

  def assert_cli_by_run_id(cmd, config_path:)
    out, err, status = cli(cmd, subject.id, "--config", config_path)
    assert_equal 0, status, "#{cmd} by run ID failed: #{err}"
    parsed = JSON.parse(out)
    assert_equal subject.id, parsed.fetch("run_id") { parsed.dig("graph", "run_id") }
  end
end
