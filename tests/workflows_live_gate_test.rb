# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/workflow_live_gate_helpers"

# Catalog availability, read-only receipts, and manual vs natural-language proposals and refusals.
class WorkflowsLiveGateProposalTest < Minitest::Test
  include WorkflowLiveGateSupport::Fixtures
  Invalid = WorkflowLiveGateSupport::Invalid

  def test_catalog_lists_every_type_with_requirements_and_a_reason_when_unavailable
    subject = waiting_run
    result = edit(subject, command: "catalog_nodes")
    assert_equal "catalog", result["status"]
    assert_initial_catalog_entries(result["nodes"].to_h { |e| [e["kind"], e] })
    assert_after_gate_catalog(subject)
  end

  def test_read_only_catalog_and_propose_write_no_request_receipts
    subject = waiting_run
    requests_dir = File.join(subject.directory, ".requests")
    edit(subject, command: "catalog_nodes", id: "same-req-1")
    edit(subject, command: "propose_edit", args: %w[approval PUBLISH], id: "same-req-1")
    assert_equal [false, "accepted", true], [File.exist?(requests_dir), *confirm_at_rev(reload(subject), id: "same-req-1").values_at("status", "enforced")]
  end

  def test_manual_and_natural_language_routes_make_the_same_proposal_without_writing
    subject = waiting_run
    before, manual = journal(subject), edit(subject, command: "propose_edit", args: %w[approval PUBLISH], id: "m1")
    text = edit(subject, command: "propose_edit", args: ["text", "Add a Human Approval gate before Publish"], id: "t1")
    assert_equal [manual.except("request_id"), "proposed", false], [text.except("request_id"), manual["status"], manual["enforced"]]
    assert_equal [true, before, false], [manual["display_path"].end_with?("Human Approval → Publish"), journal(subject), gated?(reload(subject))]
  end

  def test_manual_and_natural_language_routes_make_the_same_refusal_and_leave_the_journal_alone
    subject = waiting_run
    before, messages = journal(subject), collect_refusal_messages(subject)
    assert_equal [1, true, before], [messages.uniq.size, messages.first.match?(/too late|already started/), journal(subject)]
    assert_raises(Invalid) { edit(subject, command: "propose_edit", args: ["text", "Remove the gate"]) }
    assert_equal [true, before], [assert_raises(Invalid) { edit(subject, command: "confirm_edit", args: %w[question PUBLISH], id: "refuse-question") }.is_a?(Invalid), journal(subject)]
  end

  def test_catalog_nodes_via_control_honors_standalone_before_stage
    subject = waiting_run
    result = Giraffe::Control::RunCommands.new(config).change({"action" => "catalog_nodes", "id" => subject.id, "revision" => subject.state["revision"], "request_id" => SecureRandom.uuid, "before" => "VERIFY"})
    approval = result["nodes"].find { |n| n["kind"] == "approval" }
    assert_equal ["catalog", false], [result["status"], approval["available"]]
    assert_match(/Verify.*too late/i, approval["reason"])
  end

  private

  def assert_initial_catalog_entries(entries)
    assert_equal [%w[approval question review check tool custom risk notes], true, true, ["prompt"]],
                 [entries.keys, entries["approval"]["available"], entries["approval"]["executable"], entries["approval"]["requires"]]
    %w[question review check].each { |kind| assert_equal [false, true, false], [entries[kind]["available"], entries[kind]["reason"].is_a?(String), entries[kind]["reason"].empty?], kind }
  end

  def assert_after_gate_catalog(subject)
    edit(subject, command: "confirm_edit", args: %w[approval PUBLISH], id: "gate-1")
    entries = edit(reload(subject), command: "catalog_nodes").fetch("nodes").to_h { |e| [e["kind"], e] }
    refute entries["approval"]["available"]
    assert_match(/already sits/, entries["approval"]["reason"])
  end

  def collect_refusal_messages(subject)
    {"manual" => %w[approval VERIFY], "text" => ["text", "Add a Human Approval gate before Verify"]}.values.flat_map do |args|
      %w[propose_edit confirm_edit].map { |cmd| assert_raises(Invalid) { edit(subject, command: cmd, args: args, id: cmd == "confirm_edit" ? "refuse-#{args.first}" : nil) }.message }
    end
  end
end

# Linked workflow revisions, tamper rejection, retry idempotency, and concurrent confirmations.
class WorkflowsLiveGateRevisionTest < Minitest::Test
  include WorkflowLiveGateSupport::Fixtures
  GATE = WorkflowLiveGateSupport::GATE
  Invalid = WorkflowLiveGateSupport::Invalid
  Conflict = WorkflowLiveGateSupport::Conflict

  def test_confirmation_appends_one_linked_revision_and_replays_what_was_in_force_at_each_step
    subject = waiting_run
    before, base_rows = journal(subject), subject.store.read_states
    result = edit(subject, command: "confirm_edit", args: %w[approval PUBLISH], id: "gate-1")
    assert_equal ["accepted", true, "gate-1", true], [result["status"], result["enforced"], result["request_id"], journal(subject).start_with?(before)]
    assert_linked_revision_rows(subject, base_rows: base_rows)
  end

  def test_a_tampered_revision_chain_is_refused_on_load
    subject = waiting_run.tap { |item| edit(item, command: "confirm_edit", args: %w[approval PUBLISH], id: "gate-1") }
    lines = journal(subject).lines
    row = JSON.parse(lines.last).tap { |item| item["workflow_revision"]["parent_revision_id"] = 99 }
    File.binwrite(journal_path(subject), (lines[0...-1] + [JSON.generate(row) + "\n"]).join)
    assert_raises(Giraffe::Error) { Giraffe::Run.load(subject.path) }
  end

  def test_retrying_the_same_request_adds_no_second_gate
    subject = waiting_run
    first = edit(subject, command: "confirm_edit", args: %w[approval PUBLISH], id: "gate-1")
    after = journal(subject)
    again = edit(reload(subject), command: "confirm_edit", args: %w[approval PUBLISH], id: "gate-1")
    assert_retried_gate_idempotent(subject, first: first, again: again, after: after)
  end

  def test_concurrent_confirmations_leave_exactly_one_gate
    subject = waiting_run
    outcomes = 4.times.map { |i| Thread.new { confirm_or_error(subject.path, id: "race-#{i}") } }.map(&:value)
    assert_equal [1, true], [outcomes.count { |o| o.is_a?(Hash) }, outcomes.reject { |o| o.is_a?(Hash) }.all? { |e| e.is_a?(Invalid) || e.is_a?(Conflict) }]
    assert_equal [1, 1], [reload(subject).store.read_states.count { |r| r["workflow_revision"] }, reload(subject).workflow["nodes"].count { |n| n["kind"] == "approval" }]
  end

  private

  def assert_linked_revision_rows(subject, base_rows:)
    rows = reload(subject).store.read_states
    index = rows.index { |r| r["workflow_revision"] }
    assert_equal [base_rows.size + 1, rows.size - 1], [rows.size, index]
    assert_revision_marker(rows[index]["workflow_revision"], run_id: subject.id)
    assert_workflow_replay(rows, index: index, base: base_rows.last.dig("config", "workflow_snapshot"))
  end

  def assert_revision_marker(marker, run_id:)
    assert_equal ["operator", "gate-1", run_id, {"before" => "PUBLISH", "node_id" => GATE}, marker["id"] - 1],
                 [marker["actor"], marker["request_id"], marker["run_id"], marker["insertion_point"], marker["parent_revision_id"]]
  end

  def assert_workflow_replay(rows, index:, base:)
    rows.each_index do |i|
      plan = Giraffe::RunState.workflow_at(rows, position: i)
      i < index ? assert_equal(base, plan) : assert_includes(plan["steps"], GATE)
    end
    assert_equal rows.last["config"]["workflow_snapshot"], Giraffe::RunState.latest(rows)["config"]["workflow_snapshot"]
  end

  def assert_retried_gate_idempotent(subject, first:, again:, after:)
    assert_equal [true, true, first.values_at("request_id", "revision", "path"), after, 1],
                 [again["replayed"], again["enforced"], again.values_at("request_id", "revision", "path"), journal(subject), reload(subject).workflow["nodes"].count { |n| n["id"] == GATE }]
    assert_raises(Giraffe::Error) { edit(reload(subject), command: "confirm_edit", args: %w[approval VERIFY], id: "gate-1") }
    assert_equal after, journal(subject)
  end

  def confirm_or_error(path, id:)
    edit(Giraffe::Run.load(path), command: "confirm_edit", args: %w[approval PUBLISH], id: id)
  rescue StandardError => error
    error
  end
end

# Control expected_revision forwarding, retried proposals, template/run isolation, and route parity.
class WorkflowsLiveGateIsolationTest < Minitest::Test
  include WorkflowLiveGateSupport::Fixtures
  GATE = WorkflowLiveGateSupport::GATE
  Conflict = WorkflowLiveGateSupport::Conflict

  def test_control_forwards_expected_revision_and_ignores_stale_journal_revision
    subject = waiting_run
    assert_equal 1, Giraffe::Observer.new(File.join(tmp, "runs")).read(subject.id).dig("run", "workflow_revision_id")
    commands, stale_journal = Giraffe::Control::RunCommands.new(config), subject.state["revision"] - 1
    assert_stale_expected_revision_refused(subject, commands: commands, stale_journal: stale_journal)
    assert_control_confirm_and_replay(subject, commands: commands, stale_journal: stale_journal)
  end

  def test_a_retried_proposal_is_still_a_proposal_and_never_enforced
    subject = waiting_run
    first = edit(subject, command: "propose_edit", args: %w[approval PUBLISH], id: "look-1")
    again = edit(reload(subject), command: "propose_edit", args: %w[approval PUBLISH], id: "look-1")
    assert_equal ["proposed", false, first["path"], false], [again["status"], again["enforced"], again["path"], gated?(reload(subject))]
  end

  def test_the_edit_leaves_the_template_other_runs_and_completed_evidence_alone
    subject, other = waiting_run, waiting_run
    template, other_journal, done = Giraffe::Workflows::Library.new(config).resolve, journal(other), attempts(subject, "BUILD", "VERIFY")
    artifacts = subject.coordinator.snapshot["artifacts"].select { |a| a["family"] == "verification" }
    edit(subject, command: "confirm_edit", args: %w[approval PUBLISH], id: "gate-1")
    assert_edit_isolated(reload(subject), other: other, snapshot: {template: template, other_journal: other_journal, done: done, artifacts: artifacts})
  end

  def test_both_routes_commit_the_same_workflow
    manual, text = waiting_run, waiting_run
    a = edit(manual, command: "confirm_edit", args: %w[approval PUBLISH], id: "gate-m")
    b = edit(text, command: "confirm_edit", args: ["text", "Add a Human Approval gate before Publish"], id: "gate-t")
    assert_equal [a.except("request_id"), reload(manual).workflow], [b.except("request_id"), reload(text).workflow]
  end

  private

  def assert_stale_expected_revision_refused(subject, commands:, stale_journal:)
    err = assert_raises(Conflict) { commands.change({"action" => "confirm_edit", "id" => subject.id, "revision" => stale_journal, "request_id" => SecureRandom.uuid, "node_type" => "approval", "before" => "PUBLISH", "expected_revision" => 9}) }
    assert_equal [Giraffe::Workflows::Catalog::STALE, false], [err.message, gated?(reload(subject))]
  end

  def assert_control_confirm_and_replay(subject, commands:, stale_journal:)
    req = SecureRandom.uuid
    result = commands.change({"action" => "confirm_edit", "id" => subject.id, "revision" => stale_journal, "request_id" => req, "node_type" => "approval", "before" => "PUBLISH", "expected_revision" => 1})
    again = commands.change({"action" => "confirm_edit", "id" => subject.id, "revision" => stale_journal + 3, "request_id" => req, "node_type" => "approval", "before" => "PUBLISH", "expected_revision" => 1})
    assert_equal [true, 2, true, true], [result["enforced"], result["revision"], again["enforced"], again["replayed"]]
    assert_equal [2, 1], [Giraffe::Observer.new(File.join(tmp, "runs")).read(subject.id).dig("run", "workflow_revision_id"), reload(subject).workflow["nodes"].count { |n| n["id"] == GATE }]
  end

  def assert_edit_isolated(reloaded, other:, snapshot:)
    refute_empty snapshot[:done]
    refute_empty snapshot[:artifacts]
    assert_equal [true, snapshot[:template], snapshot[:other_journal], false], [gated?(reloaded), Giraffe::Workflows::Library.new(config).resolve, journal(other), gated?(reload(other))]
    assert_equal [snapshot[:done], snapshot[:artifacts], true], [attempts(reloaded, "BUILD", "VERIFY"), reloaded.coordinator.snapshot["artifacts"].select { |a| a["family"] == "verification" }, snapshot[:artifacts].all? { |a| a["status"] == "current" }]
  end
end

# Live gate enforcement: mid-run insertion, approval/restart persistence, candidate drift, and request_changes.
class WorkflowsLiveGateEnforcementTest < Minitest::Test
  include WorkflowLiveGateSupport::Fixtures
  GATE = WorkflowLiveGateSupport::GATE
  Invalid = WorkflowLiveGateSupport::Invalid

  def test_mid_run_insertion_while_harness_is_active_parks_cleanly_before_publish
    subject = Giraffe::Run.start(config(workflow: {"finish" => "DONE"}), ticket: ticket)
    inserted = run_with_mid_run_gate(subject)
    parked = reload(subject)
    assert_equal [true, "waiting_for_answers", nil, {}, [], "DONE"], [inserted, parked.state["status"], parked.state["error"], publish_attempts(parked), github.calls, parked.workflow["steps"].last]
    assert_observed_approval_question(parked)
  end

  def test_the_gate_stops_publication_until_an_explicit_approval_and_survives_restarts
    subject = gated_waiting_run
    question = assert_gate_blocks_publication(subject)
    assert_gate_survives_restart_and_rejects_answers(subject, question: question)
    assert_explicit_approval_publishes_once(subject, question: question)
  end

  def test_a_changed_candidate_cannot_be_approved
    subject = gated_waiting_run
    File.write(File.join(worktree(subject), "not-approved"), "unreviewed")
    assert_raises(Giraffe::Error) { edit(subject, command: "approve", args: [approval_question(subject)["id"]], id: "approve-1") }
    execute(reload(subject), data: {})
    assert_equal [false, [], {}], [progress(reload(subject)).to_h.key?("approved_at"), github.calls, publish_attempts(reload(subject))]
  end

  def test_requesting_changes_records_the_decision_and_keeps_publication_blocked
    subject = gated_waiting_run
    result = edit(subject, command: "request_changes", args: [approval_question(subject)["id"], "Reword", "the", "greeting"], id: "changes-1")
    assert_equal ["changes_requested", true], [result["status"], result["publication_blocked"]]
    assert_changes_requested_projection(reload(subject))
    assert_resume_blocked_after_changes_requested(reload(subject))
  end

  private

  def run_with_mid_run_gate(subject)
    inserted, runner, path = false, Giraffe::Runners::Scripted.new(script), subject.path
    original_call, on_audit = runner.method(:call), -> { insert_gate_once(path) }
    runner.define_singleton_method(:call) { |req| original_call.call(req).tap { inserted = on_audit.call if req.step == "audit" && !inserted } }
    Giraffe::Harness.new(subject, runner: runner, github: github).run
    inserted
  end

  def insert_gate_once(path)
    Giraffe::Controller.new(actor: "alex", request_id: "mid-run-gate", expected_revision: 1).change(Giraffe::Run.load(path), command: "confirm_edit", args: %w[approval PUBLISH])
    true
  end

  def assert_observed_approval_question(parked)
    observed = Giraffe::Observer.new(File.join(tmp, "runs")).read(parked.id).fetch("run")
    question = observed["questions"].first
    assert_equal [2, "approval", git.head(worktree(parked))], [observed["workflow_revision_id"], question["kind"], question["candidate_sha"]]
    assert_match(/1 file changed/, question["diff_summary"])
    assert_match(/\A[0-9a-f]{64}\z/, question["verification_sha256"])
  end

  def assert_gate_blocks_publication(subject)
    question = approval_question(subject)
    assert_equal ["waiting_for_answers", GATE, git.head(worktree(subject)), {}, []], [subject.state["status"], question["node_id"], question["candidate_sha"], publish_attempts(subject), github.calls]
    assert_equal [true, true], [question["diff_summary"].match?(/1 file changed/), question["verification_sha256"].match?(/\A[0-9a-f]{64}\z/)]
    assert_raises(PrGraph::Coordinator::CoordinatorError) { subject.coordinator.start("PUBLISH", worktree: worktree(subject)) }
    question
  end

  def assert_gate_survives_restart_and_rejects_answers(subject, question:)
    restarted = reload(subject)
    assert_equal question["id"], approval_question(restarted)["id"]
    execute(restarted, data: {})
    assert_raises(Giraffe::Error) { reload(subject).answer(question["id"], text: "Approved, go ahead") }
    assert_equal [[], {}, false], [execute(reload(subject), data: script) && github.calls, publish_attempts(restarted), progress(reload(subject)).to_h.key?("approved_at")]
  end

  def assert_explicit_approval_publishes_once(subject, question:)
    edit(reload(subject), command: "approve", args: [question["id"]], id: "approve-1")
    approved = reload(subject)
    assert_equal [%w[Approved operator approve-1], true, []], [progress(approved).values_at("result", "actor", "request_id"), !progress(approved)["approved_at"].nil?, github.calls]
    execute(reload(subject), data: script)
    assert_equal ["draft_pr", 1, 1], [reload(subject).state["status"], github.calls.size, publish_attempts(reload(subject)).size]
  end

  def assert_changes_requested_projection(reloaded)
    row = progress(reloaded)
    assert_equal [%w[ChangesRequested operator changes-1], "Reword the greeting", false, "paused"], [row.values_at("result", "actor", "request_id"), row["note"], row.key?("approved_at"), reloaded.state["status"]]
    gate_node = Giraffe::Observer.new(File.join(tmp, "runs")).read(reloaded.id).fetch("run")["nodes"].find { |n| n["id"] == GATE }
    assert_equal ["changes_requested", ["changes_requested", "ChangesRequested", "operator", "Reword the greeting"]], [gate_node["status"], gate_node["attempts"].last.values_at("state", "result", "actor", "note")]
  end

  def assert_resume_blocked_after_changes_requested(reloaded)
    assert_match(/Repair and re-verify/, assert_raises(Invalid) { execute(reload(reloaded), data: script) }.message)
    refreshed = reload(reloaded)
    assert_equal ["paused", [], 1, {}, []], [refreshed.state["status"], refreshed.state["questions"], progress(refreshed)["iteration"], publish_attempts(refreshed), github.calls]
    assert_raises(PrGraph::Coordinator::CoordinatorError) { refreshed.coordinator.start("PUBLISH", worktree: worktree(refreshed)) }
  end
end

# Mirrored sync and read-only restore invariants for Temper and SQLite backends.
class WorkflowsLiveGateSyncTest < Minitest::Test
  include WorkflowLiveGateSupport::Fixtures
  GATE = WorkflowLiveGateSupport::GATE

  def test_temper_and_sqlite_sync_and_restore_preserve_live_gate_read_only
    db = File.join(tmp, "mirror.sqlite")
    [[{store: "mirrored", backend: "temper"}, {context: "+test/runs"}, "restored-temper"],
     [{store: "mirrored", backend: "sqlite", database: db, context: nil}, {database: db}, "restored-sqlite"]].each do |mirror, where, folder|
      assert_synced_restore(mirror, where: where, folder: folder)
    end
  end

  def test_live_edit_during_sync_does_not_corrupt_earlier_checkpoint
    subject = waiting_run(store: "mirrored", backend: "temper")
    earlier = subject.state
    confirm_at_rev(subject, id: "gate-during-sync")
    assert_operator reload(subject).state["revision"], :>, earlier["revision"]
    assert_earlier_checkpoint_restores_ungated(subject, earlier: earlier)
  end

  private

  def assert_synced_restore(mirror, where:, folder:)
    subject = waiting_run(**mirror)
    confirm_at_rev(subject, id: "gate-sync-#{folder}")
    reloaded = reload(subject)
    assert reloaded.sync["synced"], "#{folder} sync failed"
    assert_restored_read_only_gate(reloaded, where: where, folder: folder)
  end

  def assert_restored_read_only_gate(reloaded, where:, folder:)
    runs_root = File.join(tmp, folder)
    restored_path, restored_state = Giraffe::Run.restore(reloaded.id, where: where, ticket: ticket["id"], destination: File.join(runs_root, reloaded.id))
    restored = Giraffe::Run.load(restored_path)
    assert_equal [2, true, true, 2], [restored_state.dig("workflow_revision", "id"), Giraffe::Run.inspected?(restored_path), gated?(restored), restored.workflow_revision_id]
    assert_observed_read_only_gate(runs_root, restored: restored, folder: folder)
  end

  def assert_observed_read_only_gate(runs_root, restored:, folder:)
    observed = Giraffe::Observer.new(runs_root).read(restored.id).fetch("run")
    assert_equal [2, true, true], [observed["workflow_revision_id"], observed.dig("inspection", "read_only"), observed["nodes"].any? { |n| n["id"] == GATE && n["kind"] == "approval" }]
    assert_raises(Giraffe::Error) { edit(restored, command: "confirm_edit", args: %w[approval PUBLISH], id: "blocked-#{folder}") }
  end

  def assert_earlier_checkpoint_restores_ungated(subject, earlier:)
    assert subject.store.sync(earlier)["synced"]
    restored_path, = Giraffe::Run.restore(subject.id, where: {context: "+test/runs"}, ticket: ticket["id"], destination: File.join(tmp, "restored-earlier"))
    restored = Giraffe::Run.load(restored_path)
    assert_equal [earlier["revision"], 1, false], [restored.state["revision"], restored.workflow_revision_id, gated?(restored)]
  end
end

# Post-publication refusals, run lock independence, and harness admission races.
class WorkflowsLiveGateRacesTest < Minitest::Test
  include WorkflowLiveGateSupport::Fixtures
  Invalid = WorkflowLiveGateSupport::Invalid

  def test_an_edit_after_publication_is_refused_and_changes_nothing
    subject = Giraffe::Run.start(config, ticket: ticket).tap { |item| execute(item) }
    assert_equal "draft_pr", subject.state["status"]
    before = journal(subject)
    assert_raises(Invalid) { edit(reload(subject), command: "confirm_edit", args: %w[approval PUBLISH], id: "late-1") }
    assert_equal before, journal(subject)
  end

  def test_an_edit_is_too_late_once_a_publish_attempt_is_open
    subject = start_open_publish_run
    refute_empty publish_attempts(subject), "Publish was admitted before it stopped"
    before = journal(subject)
    assert_match(/too late/, assert_raises(Invalid) { edit(subject, command: "confirm_edit", args: %w[approval PUBLISH], id: "late-1") }.message)
    assert_equal [before, false], [journal(subject), gated?(reload(subject))]
  end

  def test_the_edit_succeeds_while_the_harness_owns_the_run_lock
    subject, held, release = waiting_run.tap { |item| answer_question(item) }, Queue.new, Queue.new
    holder = Thread.new { reload(subject).lock { held << true; release.pop } }
    held.pop
    assert_edit_under_run_lock(subject, release: release, holder: holder)
    assert gated?(reload(subject))
  end

  def test_confirmation_racing_the_harness_either_gates_publish_or_is_too_late
    3.times { |n| assert_race_iteration(n) }
  end

  private

  def start_open_publish_run
    subject = Giraffe::Run.start(config, ticket: ticket)
    run_catching { execute(subject, data: script.except("pr_body")) }
    reload(subject)
  end

  def assert_edit_under_run_lock(subject, release:, holder:)
    assert_raises(Giraffe::RunLocked) { reload(subject).lock { flunk } }
    assert_equal "accepted", edit(reload(subject), command: "confirm_edit", args: %w[approval PUBLISH], id: "gate-1")["status"]
  ensure
    release << true
    holder.join
  end

  def assert_race_iteration(index)
    subject = waiting_run.tap { |item| answer_question(item) }
    starter = Thread.new { run_catching { execute(Giraffe::Run.load(subject.path)) } }
    editor = Thread.new { run_catching { edit(Giraffe::Run.load(subject.path), command: "confirm_edit", args: %w[approval PUBLISH], id: "race-#{index}") } }
    outcome = editor.value.tap { starter.value }
    assert_race_outcome(reload(subject), outcome: outcome)
  end

  def assert_race_outcome(reloaded, outcome:)
    outcome.is_a?(Hash) ? assert_race_gate_won(reloaded, outcome: outcome) : assert_race_publish_won(reloaded, outcome: outcome)
    github.calls.clear
  end

  def run_catching
    yield
  rescue StandardError => error
    error
  end

  def assert_race_gate_won(reloaded, outcome:)
    assert_equal ["accepted", true, {}, []], [outcome["status"], gated?(reloaded), publish_attempts(reloaded), github.calls]
    assert_raises(PrGraph::Coordinator::CoordinatorError) { reloaded.coordinator.start("PUBLISH", worktree: worktree(reloaded)) }
  end

  def assert_race_publish_won(reloaded, outcome:)
    assert_kind_of Invalid, outcome
    assert_match(/too late/, outcome.message)
    assert_equal [false, false, 0], [gated?(reloaded), publish_attempts(reloaded).empty?, reloaded.store.read_states.count { |r| r["workflow_revision"] }]
  end
end
