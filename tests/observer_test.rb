# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/observer_ci_context"
require "tmpdir"
require_relative "../lib/giraffe/observer"
require_relative "../lib/giraffe/control"
require_relative "support/observer_run_fixture"

class ObserverCatalogTest < Minitest::Test
  include ObserverRunFixture

  def test_empty_or_damaged_directory_and_non_uuid_restore_name
    observer = assert_uninitialized_observer
    run = start
    other = create_damaged_sibling(run)
    assert_only_restored_run(observer: observer, run: run)
    reject_unavailable_runs(other)
  end

  private def assert_uninitialized_observer
    observer = Giraffe::Observer.new(root)
    assert_empty observer.read["runs"]
    refute File.exist?(root)
    observer
  end

  private def create_damaged_sibling(run)
    File.rename(run.directory, File.join(root, "restored run"))
    other = start
    File.write(File.join(other.directory, "run.state.jsonl"), "not JSON")
    other
  end

  private def assert_only_restored_run(observer:, run:)
    result = observer.read(run.id)
    assert_equal [run.id], result["runs"].map { |row| row["run_id"] }
    assert_equal 1, result["skipped"]
    assert_equal "A greeting", result.dig("run", "ticket", "title")
  end

  private def reject_unavailable_runs(other)
    assert_raises(Giraffe::Error) { read(other.id) }
    assert_raises(Giraffe::Error) { read("../restored run") }
  end

  def test_inspected_run_is_read_only_and_reports_unavailable_paths
    run = start
    run.update(config: run.state["config"].merge("repo" => "/no/such/repo"))
    assert_nil read(run.id).dig("run", "inspection")
    assert_inspection_redacts_unavailable_paths(run)
  end

  private def assert_inspection_redacts_unavailable_paths(run)
    File.write(Giraffe::LocalStore.sibling(run.path, ".inspected.json"), JSON.generate("read_only" => true))
    inspection = read(run.id).dig("run", "inspection")
    assert_equal({"read_only" => true, "repository" => "unavailable", "worktree" => "unavailable"}, inspection)
    refute_match(/no\/such/, JSON.generate(inspection))
  end

  def test_a_restored_run_refuses_every_state_change
    run = start
    File.write(Giraffe::LocalStore.sibling(run.path, ".inspected.json"), JSON.generate("read_only" => true))
    error = assert_raises(Giraffe::Error) { Giraffe::Run.load(run.path).update(status: "paused") }
    assert_match(/read-only/, error.message)
    assert_equal({"mode" => "local", "synced" => false}, Giraffe::Run.load(run.path).sync)
  end
end

class ObserverStorageTest < Minitest::Test
  include ObserverRunFixture

  def test_no_writes_no_private_state_and_no_backend_initialization
    run = start
    before = record_private_state(run)
    snapshot = read(run.id)
    assert_read_has_no_side_effects(before: before, snapshot: snapshot)
    assert_public_state(snapshot)
  end

  private def record_private_state(run)
    run.update(config: run.state["config"].merge("backend" => "sqlite", "database" => File.join(dir, "absent.sqlite"),
                                               "repo" => "/no/such/repo", "store" => "mirrored"),
               runtime: {"calls" => {"id" => {"output" => "Private prompt"}, "charge" => {"charge" => 1.2, "state" => "started"}}})
    before = files
  end

  private def assert_read_has_no_side_effects(before:, snapshot:)
    assert_equal before, files
    refute File.exist?(File.join(dir, "absent.sqlite"))
    refute_match(/Private|absent\.sqlite|no\/such|config|commands|session|#{Regexp.escape(dir)}/, JSON.generate(snapshot))
  end

  private def assert_public_state(snapshot)
    assert_equal 1.2, snapshot.dig("run", "reserved_usd")
    assert_equal "mirrored", snapshot.dig("run", "storage", "mode")
    assert_equal "runnable", snapshot.dig("run", "nodes").find { |node| node["id"] == "TRIAGE" }["status"]
  end

  def test_storage_reports_backend_destination_and_redacted_code_only
    run = start
    assert_local_storage(run)
    storage = storage_after_sync_error(run)
    assert_redacted_storage_error(storage)
  end

  private def assert_local_storage(run)
    local = read(run.id).dig("run", "storage")
    assert_equal "local", local["backend"]
    assert_equal "This machine", local["destination"]
    assert_nil local["error_code"]
  end

  private def storage_after_sync_error(run)
    File.write(File.join(run.directory, "run.sync.json"),
               JSON.generate("mode" => "mirrored", "synced" => false, "error" => "403 token=s3cret", "code" => "access_denied"))
    storage = read(run.id).dig("run", "storage")
  end

  private def assert_redacted_storage_error(storage)
    assert_equal "access_denied", storage["error_code"]
    assert storage["failed"]
    refute_match(/s3cret|403/, JSON.generate(storage))
  end
end

class ObserverArtifactIntegrityTest < Minitest::Test
  include ObserverRunFixture

  def test_artifact_integrity_is_empty_without_artifacts
    run = start
    assert read(run.id).dig("run", "nodes").all? { |node| node["artifacts"].empty? }
  end

  def test_tampered_and_missing_blobs_report_per_artifact_integrity_without_wiping_evidence
    run, artifact = record_triage_brief
    blob = File.join(run.directory, artifact["content_ref"])
    assert_equal "verified", read(run.id).dig("run", "nodes").find { |n| n["id"] == "TRIAGE" }["artifacts"].first.dig("integrity", "state")

    assert_tampered_blob(blob: blob, run: run)

    assert_missing_blob(blob: blob, run: run)
  end

  private def record_triage_brief
    run = start
    triage = run.coordinator.start("TRIAGE")
    brief = {"summary" => "x", "clauses" => [{"id" => "AC-1", "text" => "Works"}]}
    artifact = store_artifact(run, metadata: triage_metadata(triage), content: brief)
    [run, artifact]
  end

  private def triage_metadata(triage)
    {"family" => "triage_brief", "node" => "TRIAGE", "attempt_id" => triage["attempt_id"],
            "producer" => "triage", "perspective" => "automated_check", "input_sha" => "a" * 40, "candidate_sha" => nil,
            "wake_id" => nil, "covered_outcomes" => [], "content_type" => "application/json"}
  end

  private def assert_tampered_blob(blob:, run:)
    File.open(blob, "a") { |file| file.write("tampered") }
    tampered = read(run.id).dig("run", "nodes").find { |n| n["id"] == "TRIAGE" }["artifacts"].first
    assert_equal "mismatch", tampered.dig("integrity", "state")
    assert tampered.dig("integrity", "actual_sha256")
    assert_equal false, tampered["preview_available"]
  end

  private def assert_missing_blob(blob:, run:)
    File.delete(blob)
    missing = read(run.id).dig("run", "nodes").find { |n| n["id"] == "TRIAGE" }["artifacts"].first
    assert_equal "missing", missing.dig("integrity", "state")
    assert_equal false, missing["preview_available"]
  end
end

class ObserverQuestionActivityTest < Minitest::Test
  include ObserverRunFixture

  def test_cursor_and_metadata_progress_when_a_question_parks_the_run
    run = start
    attempt, result = assert_cursor_advanced_to_attempt(run)
    before, parked = park_on_question(run: run, attempt: attempt, result: result)
    assert_redacted_question_events(before: before, parked: parked, attempt: attempt)
    assert_question_metadata(parked: parked, result: result, run: run)
  end

  private def assert_question_metadata(parked:, result:, run:)
    assert_parked_state(parked: parked, result: result)
    reject_invalid_cursors(run)
  end

  private def assert_cursor_advanced_to_attempt(run)
    cursor = read(run.id).dig("run", "cursor")
    attempt = run.coordinator.start("TRIAGE")
    result = read(run.id, after: cursor)["run"]
    assert_attempt_event(result: result, cursor: cursor)
    [attempt, result]
  end

  private def assert_attempt_event(result:, cursor:)
    assert_equal ["node"], result["events"].map { |e| e["e"] }
    assert_equal cursor + 1, result["next_cursor"]
  end

  private def park_on_question(run:, attempt:, result:)
    run.update(status: "waiting_for_answers", questions: [{"id" => "q", "attempt_id" => attempt["attempt_id"], "text" => "Which greeting?"}])
    before = files
    parked = read(run.id, after: result["next_cursor"])["run"]
    [before, parked]
  end

  private def assert_redacted_question_events(before:, parked:, attempt:)
    assert_equal before, files
    assert_equal %w[question pause], parked["events"].map { |event| event.fetch("e") }
    assert_equal ["TRIAGE", "q", attempt["attempt_id"]], parked["events"].first.values_at("node", "question_id", "attempt_id")
    assert_equal "waiting_for_answers", parked["events"].last.fetch("status")
    refute_includes JSON.generate(parked["events"]), "Which greeting?"
  end

  private def assert_parked_state(parked:, result:)
    assert_operator parked["revision"], :>, result["revision"]
    assert_equal "waiting_for_answers", parked["nodes"].find { |node| node["id"] == "TRIAGE" }["status"]
    assert_equal "Which greeting?", parked["questions"].first["text"]
  end

  private def reject_invalid_cursors(run)
    assert_raises(Giraffe::Error) { read(run.id, after: 999) }
    assert_raises(Giraffe::Error) { read(run.id, after: -1) }
  end

  def test_activity_outbox_survives_an_interrupted_append_without_duplicate_events
    run = start
    interrupt_activity_append(run)
    restored = recover_and_answer(run)
    assert_replayed_activity(restored)
  end

  private def interrupt_activity_append(run)
    log = run.store.event_log
    log.define_singleton_method(:emit_many) { |*| raise IOError, "simulated interrupted append" }
    assert_raises(IOError) do
      run.update(status: "waiting_for_answers", questions: [{"id" => "q", "text" => "Which greeting?"}])
    end
  end

  private def recover_and_answer(run)
    flush_activity_outbox(run)
    restored = Giraffe::Run.load(run.path)
    restored.answer("q", text: "Private answer")
    restored.update(status: "running")
    restored
  end

  private def flush_activity_outbox(run)
    restored = Giraffe::Run.load(run.path)
    restored.sync
  end

  private def assert_replayed_activity(restored)
    events = restored.events.drop(1)
    assert_equal %w[question pause answer resume], events.map { |event| event.fetch("e") }
    assert_equal ["q", "q"], events.filter_map { |event| event["question_id"] }
    assert events.all? { |event| Time.iso8601(event.fetch("ts")) }
    refute_includes JSON.generate(events), "Private answer"
  end
end

class ObserverActivityPageTest < Minitest::Test
  include ObserverRunFixture

  def test_a_long_tail_record_does_not_hide_an_active_run
    run = start
    run.checkpoint("large", value: "x" * 200_000)
    assert_equal run.state["revision"], read.fetch("runs").first.fetch("revision")
  end

  def test_pages_are_contiguous_and_do_not_include_private_task_descriptions
    run = start
    emit_private_task_events(run)
    assert_latest_page(run)
    first, following = read_contiguous_pages(run)
    assert_public_events(first: first, following: following)
  end

  private def emit_private_task_events(run)
    attempt = run.coordinator.start("TRIAGE")
    tasks = Array.new(110) do |index|
      {"e" => "task", "node" => "TRIAGE", "task_id" => index, "attempt_id" => attempt["attempt_id"], "desc" => "Private details"}
    end
    run.store.event_log.emit_many(run.path, run_id: run.id, session: run.state["session"], payloads: tasks)
  end

  private def assert_latest_page(run)
    latest = read(run.id)["run"]
    assert_equal (13..112).to_a, latest["events"].map { |event| event["seq"] }
  end

  private def read_contiguous_pages(run)
    first = read(run.id, after: 0)["run"]
    assert_equal 112, first["cursor"]
    assert_equal 100, first["next_cursor"]
    following = read(run.id, after: first["next_cursor"])["run"]
    [first, following]
  end

  private def assert_public_events(first:, following:)
    events = first["events"] + following["events"]
    assert_equal (1..112).to_a, events.map { |event| event["seq"] }
    refute_includes JSON.generate(events), "Private details"
  end

  def test_symlinked_directory_and_duplicate_identity_are_refused
    run = start
    link = assert_symlinked_run_is_skipped(run)
    assert_symlinked_artifacts_are_refused(run)
    assert_duplicate_identity_is_refused(run: run, link: link)
  end

  private def assert_symlinked_run_is_skipped(run)
    link = File.join(root, "link")
    File.symlink(run.directory, link)
    assert_equal 1, read["runs"].size
    File.unlink(link)
    link
  end

  private def assert_symlinked_artifacts_are_refused(run)
    File.symlink(dir, File.join(run.directory, "run.artifacts"))
    assert_raises(Giraffe::Error) { read(run.id) }
    File.unlink(File.join(run.directory, "run.artifacts"))
  end

  private def assert_duplicate_identity_is_refused(run:, link:)
    FileUtils.cp_r(run.directory, link)
    assert_raises(Giraffe::Error) { read(run.id) }
  end
end

class ObserverProgressTest < Minitest::Test
  include ObserverRunFixture

  def test_projects_usage_build_progress_blocking_findings_and_ci_watch_heartbeats
    run = start_with_build_and_ci
    observed = read(run.id).fetch("run")
    assert_projected_build(observed)
    assert_ci_progress(observed)
    refute_includes JSON.generate(observed), "/Users/secret"
  end

  BUILD_FIRST_SHA = "1" * 40
  BUILD_FIX_SHA = "2" * 40
  CI_HEARTBEAT = "Poll 3/120 · 2 passed, 1 pending, 0 failed · 60s elapsed"

  private def start_with_build_and_ci
    run = start
    build_id = start_projection_attempt(run, node: "BUILD")
    ci_id = start_projection_attempt(run, node: "CI-WATCH")
    emit_projection_event(run, node: "CI-WATCH", attempt: ci_id, details: {"phase" => "partial", "note" => CI_HEARTBEAT})
    run.tap { |entry| entry.update(status: "paused", runtime: progress_runtime(build_id: build_id, ci_id: ci_id)) }
  end

  private def start_projection_attempt(run, node:)
    attempt = SecureRandom.uuid
    emit_projection_event(run, node: node, attempt: attempt, details: {"phase" => "start"})
    attempt
  end

  private def emit_projection_event(run, node:, attempt:, details:)
    payload = {"e" => "node", "node" => node, "attempt_id" => attempt, "iteration" => 1}.merge(details)
    run.store.event_log.emit(run.path, run_id: run.id, session: run.state["session"], payload: payload)
  end

  private def progress_runtime(build_id:, ci_id:)
    {"calls" => build_calls(build_id),
     "build_commits" => {"build:#{build_id}:S1" => BUILD_FIRST_SHA, "build:#{build_id}:fix-0" => BUILD_FIX_SHA},
     "ci_watch_progress" => {"attempt_id" => ci_id, "polls" => 3, "max_polls" => 120,
                             "passed" => 2, "pending" => 1, "failed" => 0, "elapsed_seconds" => 60}}
  end

  private def build_calls(build_id)
    {"c1" => finished_call("build", cost: 5.36, turns: 368),
     "c2" => finished_call("review", cost: 1.32, turns: 10),
     "r1" => {"role" => "review", "attempt" => build_id, "output" => {"questions" => [], "findings" => findings}}}
  end

  private def finished_call(role, cost:, turns:)
    {"role" => role, "charge" => cost, "state" => "finished", "usage" => {"cost_usd" => cost, "turns" => turns}}
  end

  private def findings
    [
      {"id" => "f-1", "severity" => "blocking", "file" => "lib/giraffe/view.rb", "reason" => "Handle nil state cleanly"},
      {"id" => "f-2", "severity" => "nit", "file" => "lib/giraffe/view.rb", "reason" => "Minor style"},
      {"id" => "f-3", "severity" => "blocking", "file" => "/Users/secret/path.rb", "reason" => "Contains /Users/secret/path.rb"}
    ]
  end

  private def assert_projected_build(observed)
    assert_usage_by_role(observed)
    build = observed.fetch("nodes").find { |row| row["id"] == "BUILD" }
    assert_equal 6.68, build.dig("usage", "cost_usd")
    assert_equal 378, build.dig("usage", "turns")
    assert_build_evidence(build)
  end

  private def assert_usage_by_role(observed)
    assert_equal [
      {"role" => "build", "cost_usd" => 5.36, "turns" => 368, "calls" => 1},
      {"role" => "review", "cost_usd" => 1.32, "turns" => 10, "calls" => 1}
    ], observed.fetch("usage_by_role")
  end

  private def assert_build_evidence(build)
    assert_equal [{"unit" => "S1", "sha" => BUILD_FIRST_SHA}, {"unit" => "fix-0", "sha" => BUILD_FIX_SHA}], build.fetch("build_commits")
    assert_equal [{"id" => "f-1", "file" => "lib/giraffe/view.rb", "reason" => "Handle nil state cleanly"}], build.fetch("blocking_findings")
  end

  private def assert_ci_progress(observed)
    ci_node = observed.fetch("nodes").find { |row| row["id"] == "CI-WATCH" }
    assert_equal 3, ci_node.dig("ci_progress", "polls")
    assert_equal 2, ci_node.dig("ci_progress", "passed")
    assert_equal 1, ci_node.dig("ci_progress", "pending")
    assert_ci_heartbeat_event(observed)
  end

  private def assert_ci_heartbeat_event(observed)
    partial_event = observed.fetch("events").find { |e| e["node"] == "CI-WATCH" && e["phase"] == "partial" }
    assert_equal "Poll 3/120 · 2 passed, 1 pending, 0 failed · 60s elapsed", partial_event&.fetch("note")
  end
end

class ObserverCiHeartbeatTest < Minitest::Test
  include ObserverRunFixture

  def test_ci_watch_emits_partial_heartbeat_and_progress_checkpoint_while_pending
    context = ObserverCiContext.new
    sleeps = []
    Giraffe::Steps::CiWatch.new(sleeper: ->(interval) { sleeps << interval }).call(context)
    assert_ci_settled(context, sleeps: sleeps)
    assert_ci_checkpoint(context.checkpoints)
  end

  private def assert_ci_settled(context, sleeps:)
    partials = context.run.coordinator.partials
    assert_equal "passed", context.result["overall"]
    assert_equal 1, sleeps.size
    assert_equal 1, partials.size
    assert_ci_heartbeat(partials.first)
  end

  private def assert_ci_heartbeat(partial)
    assert_equal ["CI-WATCH", "att-ci-1"], partial.first(2)
    assert_match(/Poll 1\/120 · 1 passed, 1 pending, 0 failed/, partial.last)
  end

  private def assert_ci_checkpoint(checkpoints)
    assert_equal "ci_watch_progress", checkpoints.first.first
    expected = {"attempt_id" => "att-ci-1", "polls" => 1, "max_polls" => 120, "passed" => 1, "pending" => 1, "failed" => 0}
    assert_equal expected, checkpoints.first.last.slice(*expected.keys)
  end
end

class ObserverWorktreeTest < Minitest::Test
  include ObserverRunFixture

  def test_worktree_summary_exposes_branch_commits_and_diff_stat_without_host_paths
    run = start_with_worktree
    assert_worktree_summary(read(run.id).fetch("run").fetch("worktree_summary"))
  end

  private def start_with_worktree
    run = start
    wt = File.join(run.directory, "worktree")
    initialize_branch(wt)
    record_worktree(run, base: commit_base(wt))
    run.tap { commit_worktree_edits(wt) }
  end

  private def record_worktree(run, base:)
    attempt = SecureRandom.uuid
    emit_worktree_event(run, attempt: attempt, phase: "start")
    store_artifact(run, metadata: worktree_metadata(attempt, base: base), content: {"branch" => "giraffe/demo-1", "base_sha" => base})
    emit_worktree_event(run, attempt: attempt, phase: "done")
  end

  private def emit_worktree_event(run, attempt:, phase:)
    payload = {"e" => "node", "node" => "WORKTREE", "phase" => phase, "attempt_id" => attempt, "iteration" => 1}
    run.store.event_log.emit(run.path, run_id: run.id, session: run.state["session"], payload: payload)
  end

  private def worktree_metadata(attempt, base:)
    {"family" => "worktree_manifest", "node" => "WORKTREE", "attempt_id" => attempt,
     "producer" => "worktree", "perspective" => "automated_check", "input_sha" => base,
     "candidate_sha" => nil, "wake_id" => nil, "covered_outcomes" => [], "content_type" => "application/json"}
  end

  private def initialize_branch(wt)
    FileUtils.mkdir_p(wt)
    system("git", "-C", wt, "init", "-q", exception: true)
    system("git", "-C", wt, "config", "user.email", "test@example.com", exception: true)
    system("git", "-C", wt, "config", "user.name", "Test", exception: true)
    system("git", "-C", wt, "checkout", "-q", "-b", "giraffe/demo-1", exception: true)
  end

  private def commit_base(wt)
    File.write(File.join(wt, "app.rb"), "puts 'a'\n")
    system("git", "-C", wt, "add", "app.rb", exception: true)
    system("git", "-C", wt, "commit", "-q", "-m", "base", exception: true)
    base = `git -C #{wt} rev-parse HEAD`.strip
  end

  private def commit_worktree_edits(wt)
    File.write(File.join(wt, "app.rb"), "puts 'a'\nputs 'b'\nputs 'c'\n")
    system("git", "-C", wt, "add", "app.rb", exception: true)
    system("git", "-C", wt, "commit", "-q", "-m", "update", exception: true)
  end

  private def assert_worktree_summary(summary)
    assert_equal "giraffe/demo-1", summary.fetch("branch")
    assert_equal 1, summary.fetch("commit_count")
    assert_equal false, summary.fetch("dirty")
    assert_worktree_diff(summary)
  end

  private def assert_worktree_diff(summary)
    assert_equal "1 file changed, +2 -0", summary.fetch("summary")
    assert_equal [{"path" => "app.rb", "insertions" => 2, "deletions" => 0}], summary.fetch("files")
    refute_includes JSON.generate(summary), dir
  end
end

class ObserverRestoreAndRevisionTest < Minitest::Test
  include ObserverRunFixture

  def test_catalog_discovers_managed_restored_runs_and_control_restore_is_idempotent
    run = start
    move_to_managed_restore(run)

    assert_discovered_restore(run)

    assert_restore_receipt(run)
  end

  private def move_to_managed_restore(run)
    restored_root = File.join(root, "restored")
    FileUtils.mkdir_p(restored_root)
    dest = File.join(restored_root, run.id)
    FileUtils.mv(run.directory, dest)
    File.write(File.join(dest, "run.inspected.json"), JSON.generate("read_only" => true))
  end

  private def assert_discovered_restore(run)
    observed = read(run.id)
    row = observed.fetch("runs").find { |r| r["run_id"] == run.id }
    assert_equal true, row["restored"]
    assert_equal true, observed.dig("run", "inspection", "read_only")
  end

  private def assert_restore_receipt(run)
    reply = Giraffe::Control::Restore.new(config).call({"action" => "restore", "run_id" => run.id, "context" => "+team/proj"})
    assert_equal({"status" => "restored", "run_id" => run.id, "already_restored" => true}, reply)
    assert_raises(Giraffe::Control::Refusal) do
      Giraffe::Control::Restore.new(config).call({"action" => "restore", "run_id" => run.id, "context" => "../escape"})
    end
  end

  def test_projects_workflow_revision_chain_and_diffs_for_mid_run_edits
    run = insert_review_step

    revisions = assert_revision_chain(run)
    assert_insertion_revision(revisions)
  end

  private def insert_review_step
    snap1 = Giraffe::Workflows::Library.new(config).resolve("default")
    run = Giraffe::Run.start(config.pinned(snap1), ticket: {"id" => "DEMO-1", "title" => "A greeting", "description" => "Desc"})
    Giraffe::Workflows::Revision.confirm!(run, actor: "alice", request_id: SecureRandom.uuid,
                                               node_type: "approval", before: "PUBLISH", expected_revision: 1)
    run
  end

  private def assert_revision_chain(run)
    observed = read(run.id).fetch("run")
    assert_equal 2, observed.fetch("workflow_revision_id")
    revisions = observed.fetch("workflow_revisions")
    assert_initial_revision(revisions)
    revisions
  end

  private def assert_initial_revision(revisions)
    assert_equal [1, 2], revisions.map { |r| r["id"] }
    assert_equal "initial", revisions.first["kind"]
  end

  private def assert_insertion_revision(revisions)
    assert_equal "insertion", revisions.last["kind"]
    assert_equal "alice", revisions.last["actor"]
    assert_equal 1, revisions.last["parent_revision_id"]
    assert_inserted_approval(revisions)
  end

  private def assert_inserted_approval(revisions)
    assert_equal "PUBLISH", revisions.last.dig("insertion_point", "before")
    assert_equal 1, revisions.last["added_nodes"].size
    assert_equal "approval", revisions.last.dig("added_nodes", 0, "kind")
  end
end
