# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "../lib/giraffe/observer"
require_relative "../lib/giraffe/control"

class ObserverTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir
    @root = File.join(@dir, "runs")
    @config = Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "repo" => @dir, "runs_dir" => @root, "github_repo" => "example/app", "store" => "local",
      "checks" => [["true"]], "spec_command" => ["ruby", "{spec}"], "profiles" => {}))
  end

  def teardown = FileUtils.remove_entry(@dir)

  def start
    ticket = {"id" => "DEMO-1", "title" => "A greeting", "description" => "Private ticket details"}
    Giraffe::Run.start(@config, ticket: ticket)
  end

  def read(id = nil, after: nil) = Giraffe::Observer.new(@root).read(id, after: after)
  def files = Dir[File.join(@root, "**", "*")].to_h { |f| [f, [File.mtime(f), File.size(f)]] }

  def test_empty_or_damaged_directory_and_non_uuid_restore_name
    observer = Giraffe::Observer.new(@root)
    assert_empty observer.read["runs"]
    refute File.exist?(@root)
    run = start
    File.rename(run.directory, File.join(@root, "restored run"))
    other = start
    File.write(File.join(other.directory, "run.state.jsonl"), "not JSON")
    result = observer.read(run.id)
    assert_equal [run.id], result["runs"].map { |row| row["run_id"] }
    assert_equal 1, result["skipped"]
    assert_equal "A greeting", result.dig("run", "ticket", "title")
    assert_raises(Giraffe::Error) { read(other.id) }
    assert_raises(Giraffe::Error) { read("../restored run") }
  end

  def test_inspected_run_is_read_only_and_reports_unavailable_paths
    run = start
    run.update(config: run.state["config"].merge("repo" => "/no/such/repo"))
    assert_nil read(run.id).dig("run", "inspection")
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

  def test_no_writes_no_private_state_and_no_backend_initialization
    run = start
    run.update(config: run.state["config"].merge("backend" => "sqlite", "database" => File.join(@dir, "absent.sqlite"),
                                               "repo" => "/no/such/repo", "store" => "mirrored"),
               runtime: {"calls" => {"id" => {"output" => "Private prompt"}, "charge" => {"charge" => 1.2, "state" => "started"}}})
    before = files
    snapshot = read(run.id)
    assert_equal before, files
    refute File.exist?(File.join(@dir, "absent.sqlite"))
    refute_match(/Private|absent\.sqlite|no\/such|config|commands|session|#{Regexp.escape(@dir)}/, JSON.generate(snapshot))
    assert_equal 1.2, snapshot.dig("run", "reserved_usd")
    assert_equal "mirrored", snapshot.dig("run", "storage", "mode")
    assert_equal "runnable", snapshot.dig("run", "nodes").find { |node| node["id"] == "TRIAGE" }["status"]
  end

  def test_storage_reports_backend_destination_and_redacted_code_only
    run = start
    local = read(run.id).dig("run", "storage")
    assert_equal "local", local["backend"]
    assert_equal "This machine", local["destination"]
    assert_nil local["error_code"]
    File.write(File.join(run.directory, "run.sync.json"),
               JSON.generate("mode" => "mirrored", "synced" => false, "error" => "403 token=s3cret", "code" => "access_denied"))
    storage = read(run.id).dig("run", "storage")
    assert_equal "access_denied", storage["error_code"]
    assert storage["failed"]
    refute_match(/s3cret|403/, JSON.generate(storage))
  end

  def test_artifact_integrity_is_empty_without_artifacts
    run = start
    assert read(run.id).dig("run", "nodes").all? { |node| node["artifacts"].empty? }
  end

  def test_tampered_and_missing_blobs_report_per_artifact_integrity_without_wiping_evidence
    run = start
    triage = run.coordinator.start("TRIAGE")
    meta = {"family" => "triage_brief", "node" => "TRIAGE", "attempt_id" => triage["attempt_id"],
            "producer" => "triage", "perspective" => "automated_check", "input_sha" => "a" * 40, "candidate_sha" => nil,
            "wake_id" => nil, "covered_outcomes" => [], "content_type" => "application/json"}
    brief = {"summary" => "x", "clauses" => [{"id" => "AC-1", "text" => "Works"}]}
    artifact = run.store.artifact_log.store(Giraffe::LocalStore.sibling(run.path, ".artifacts.jsonl"),
                                            execution_path: run.path, run_id: run.id, session: run.state["session"],
                                            metadata: meta, content: JSON.generate(brief))
    blob = File.join(run.directory, artifact["content_ref"])
    assert_equal "verified", read(run.id).dig("run", "nodes").find { |n| n["id"] == "TRIAGE" }["artifacts"].first.dig("integrity", "state")

    File.open(blob, "a") { |file| file.write("tampered") }
    tampered = read(run.id).dig("run", "nodes").find { |n| n["id"] == "TRIAGE" }["artifacts"].first
    assert_equal "mismatch", tampered.dig("integrity", "state")
    assert tampered.dig("integrity", "actual_sha256")
    assert_equal false, tampered["preview_available"]

    File.delete(blob)
    missing = read(run.id).dig("run", "nodes").find { |n| n["id"] == "TRIAGE" }["artifacts"].first
    assert_equal "missing", missing.dig("integrity", "state")
    assert_equal false, missing["preview_available"]
  end

  def test_cursor_and_metadata_progress_when_a_question_parks_the_run
    run = start
    cursor = read(run.id).dig("run", "cursor")
    attempt = run.coordinator.start("TRIAGE")
    result = read(run.id, after: cursor)["run"]
    assert_equal ["node"], result["events"].map { |e| e["e"] }
    assert_equal cursor + 1, result["next_cursor"]
    run.update(status: "waiting_for_answers", questions: [{"id" => "q", "attempt_id" => attempt["attempt_id"], "text" => "Which greeting?"}])
    before = files
    parked = read(run.id, after: result["next_cursor"])["run"]
    assert_equal before, files
    assert_equal %w[question pause], parked["events"].map { |event| event.fetch("e") }
    assert_equal ["TRIAGE", "q", attempt["attempt_id"]], parked["events"].first.values_at("node", "question_id", "attempt_id")
    assert_equal "waiting_for_answers", parked["events"].last.fetch("status")
    refute_includes JSON.generate(parked["events"]), "Which greeting?"
    assert_operator parked["revision"], :>, result["revision"]
    assert_equal "waiting_for_answers", parked["nodes"].find { |node| node["id"] == "TRIAGE" }["status"]
    assert_equal "Which greeting?", parked["questions"].first["text"]
    assert_raises(Giraffe::Error) { read(run.id, after: 999) }
    assert_raises(Giraffe::Error) { read(run.id, after: -1) }
  end

  def test_activity_outbox_survives_an_interrupted_append_without_duplicate_events
    run = start
    log = run.store.event_log
    log.define_singleton_method(:emit_many) { |*| raise IOError, "simulated interrupted append" }
    assert_raises(IOError) do
      run.update(status: "waiting_for_answers", questions: [{"id" => "q", "text" => "Which greeting?"}])
    end
    restored = Giraffe::Run.load(run.path)
    restored.sync
    restored = Giraffe::Run.load(run.path)
    restored.answer("q", text: "Private answer")
    restored.update(status: "running")
    events = restored.events.drop(1)
    assert_equal %w[question pause answer resume], events.map { |event| event.fetch("e") }
    assert_equal ["q", "q"], events.filter_map { |event| event["question_id"] }
    assert events.all? { |event| Time.iso8601(event.fetch("ts")) }
    refute_includes JSON.generate(events), "Private answer"
  end

  def test_a_long_tail_record_does_not_hide_an_active_run
    run = start
    run.checkpoint("large", value: "x" * 200_000)
    assert_equal run.state["revision"], read.fetch("runs").first.fetch("revision")
  end

  def test_pages_are_contiguous_and_do_not_include_private_task_descriptions
    run = start
    attempt = run.coordinator.start("TRIAGE")
    tasks = Array.new(110) do |index|
      {"e" => "task", "node" => "TRIAGE", "task_id" => index, "attempt_id" => attempt["attempt_id"], "desc" => "Private details"}
    end
    run.store.event_log.emit_many(run.path, run_id: run.id, session: run.state["session"], payloads: tasks)
    latest = read(run.id)["run"]
    assert_equal (13..112).to_a, latest["events"].map { |event| event["seq"] }
    first = read(run.id, after: 0)["run"]
    assert_equal 112, first["cursor"]
    assert_equal 100, first["next_cursor"]
    following = read(run.id, after: first["next_cursor"])["run"]
    events = first["events"] + following["events"]
    assert_equal (1..112).to_a, events.map { |event| event["seq"] }
    refute_includes JSON.generate(events), "Private details"
  end

  def test_symlinked_directory_and_duplicate_identity_are_refused
    run = start
    link = File.join(@root, "link")
    File.symlink(run.directory, link)
    assert_equal 1, read["runs"].size
    File.unlink(link)
    File.symlink(@dir, File.join(run.directory, "run.artifacts"))
    assert_raises(Giraffe::Error) { read(run.id) }
    File.unlink(File.join(run.directory, "run.artifacts"))
    FileUtils.cp_r(run.directory, link)
    assert_raises(Giraffe::Error) { read(run.id) }
  end

  def test_projects_usage_build_progress_blocking_findings_and_ci_watch_heartbeats
    run = start
    build_id = SecureRandom.uuid
    sha1 = "1" * 40
    sha2 = "2" * 40
    run.store.event_log.emit(run.path, run_id: run.id, session: run.state["session"],
                             payload: {"e" => "node", "node" => "BUILD", "phase" => "start", "attempt_id" => build_id, "iteration" => 1})
    ci_id = SecureRandom.uuid
    run.store.event_log.emit(run.path, run_id: run.id, session: run.state["session"],
                             payload: {"e" => "node", "node" => "CI-WATCH", "phase" => "start", "attempt_id" => ci_id, "iteration" => 1})
    run.store.event_log.emit(run.path, run_id: run.id, session: run.state["session"],
                             payload: {"e" => "node", "node" => "CI-WATCH", "phase" => "partial", "attempt_id" => ci_id, "iteration" => 1,
                                       "note" => "Poll 3/120 · 2 passed, 1 pending, 0 failed · 60s elapsed"})
    run.update(
      status: "paused",
      runtime: {
        "calls" => {
          "c1" => {"role" => "build", "charge" => 5.36, "state" => "finished", "usage" => {"cost_usd" => 5.36, "turns" => 368}},
          "c2" => {"role" => "review", "charge" => 1.32, "state" => "finished", "usage" => {"cost_usd" => 1.32, "turns" => 10}},
          "r1" => {
            "role" => "review", "attempt" => build_id,
            "output" => {
              "questions" => [],
              "findings" => [
                {"id" => "f-1", "severity" => "blocking", "file" => "lib/giraffe/view.rb", "reason" => "Handle nil state cleanly"},
                {"id" => "f-2", "severity" => "nit", "file" => "lib/giraffe/view.rb", "reason" => "Minor style"},
                {"id" => "f-3", "severity" => "blocking", "file" => "/Users/secret/path.rb", "reason" => "Contains /Users/secret/path.rb"}
              ]
            }
          }
        },
        "build_commits" => {
          "build:#{build_id}:S1" => sha1,
          "build:#{build_id}:fix-0" => sha2
        },
        "ci_watch_progress" => {
          "attempt_id" => ci_id, "polls" => 3, "max_polls" => 120,
          "passed" => 2, "pending" => 1, "failed" => 0, "elapsed_seconds" => 60
        }
      }
    )

    observed = read(run.id).fetch("run")
    assert_equal [
      {"role" => "build", "cost_usd" => 5.36, "turns" => 368, "calls" => 1},
      {"role" => "review", "cost_usd" => 1.32, "turns" => 10, "calls" => 1}
    ], observed.fetch("usage_by_role")

    build_node = observed.fetch("nodes").find { |row| row["id"] == "BUILD" }
    assert_equal 6.68, build_node.dig("usage", "cost_usd")
    assert_equal 378, build_node.dig("usage", "turns")
    assert_equal [{"unit" => "S1", "sha" => sha1}, {"unit" => "fix-0", "sha" => sha2}], build_node.fetch("build_commits")
    assert_equal [{"id" => "f-1", "file" => "lib/giraffe/view.rb", "reason" => "Handle nil state cleanly"}], build_node.fetch("blocking_findings")

    ci_node = observed.fetch("nodes").find { |row| row["id"] == "CI-WATCH" }
    assert_equal 3, ci_node.dig("ci_progress", "polls")
    assert_equal 2, ci_node.dig("ci_progress", "passed")
    assert_equal 1, ci_node.dig("ci_progress", "pending")
    partial_event = observed.fetch("events").find { |e| e["node"] == "CI-WATCH" && e["phase"] == "partial" }
    assert_equal "Poll 3/120 · 2 passed, 1 pending, 0 failed · 60s elapsed", partial_event&.fetch("note")
    refute_includes JSON.generate(observed), "/Users/secret"
  end

  def test_ci_watch_emits_partial_heartbeat_and_progress_checkpoint_while_pending
    checkpoints = []
    partials = []
    polls = 0
    coordinator = Struct.new(:partials) do
      def partial(node, attempt_id:, note:) = partials << [node, attempt_id, note]
    end.new(partials)
    run = Struct.new(:coordinator) do
      def check_cancelled! = nil
    end.new(coordinator)
    github = Struct.new(:calls) do
      def reconcile_ci(**)
        self.calls += 1
        overall = calls == 1 ? "pending" : "passed"
        {"overall" => overall, "authoritative_run_ids" => %w[r1 r2],
         "checks" => [{"run_id" => "r1", "state" => "passed"}, {"run_id" => "r2", "state" => overall == "pending" ? "pending" : "passed"}]}
      end
    end.new(0)
    context = Struct.new(:run, :github, :checkpoints) do
      def node = "CI-WATCH"
      def attempt = "att-ci-1"
      def checkpoint(key, value:) = checkpoints << [key, value]
      def artifact(_family) = {"repository" => {"name_with_owner" => "example/app"}, "pull_request" => {"number" => 7}}
      def candidate = "a" * 40
    end.new(run, github, checkpoints)

    step = Giraffe::Steps::CiWatch.new(sleeper: ->(_) { polls += 1 })
    step.instance_variable_set(:@context, context)
    step.instance_variable_set(:@published, {"repository" => {"name_with_owner" => "example/app"}, "pull_request" => {"number" => 7}})
    result = step.send(:observe, "wake-1")
    assert_equal "passed", result["overall"]
    assert_equal 1, polls
    assert_equal 1, partials.size
    assert_equal ["CI-WATCH", "att-ci-1"], partials.first.first(2)
    assert_match(/Poll 1\/120 · 1 passed, 1 pending, 0 failed/, partials.first.last)
    assert_equal "ci_watch_progress", checkpoints.first.first
    assert_equal({"attempt_id" => "att-ci-1", "polls" => 1, "max_polls" => 120, "passed" => 1, "pending" => 1, "failed" => 0},
                 checkpoints.first.last.slice("attempt_id", "polls", "max_polls", "passed", "pending", "failed"))
  end

  def test_worktree_summary_exposes_branch_commits_and_diff_stat_without_host_paths
    run = start
    wt = File.join(run.directory, "worktree")
    FileUtils.mkdir_p(wt)
    system("git", "-C", wt, "init", "-q", exception: true)
    system("git", "-C", wt, "config", "user.email", "test@example.com", exception: true)
    system("git", "-C", wt, "config", "user.name", "Test", exception: true)
    system("git", "-C", wt, "checkout", "-q", "-b", "giraffe/demo-1", exception: true)
    File.write(File.join(wt, "app.rb"), "puts 'a'\n")
    system("git", "-C", wt, "add", "app.rb", exception: true)
    system("git", "-C", wt, "commit", "-q", "-m", "base", exception: true)
    base = `git -C #{wt} rev-parse HEAD`.strip

    wt_attempt = SecureRandom.uuid
    run.store.event_log.emit(run.path, run_id: run.id, session: run.state["session"],
                             payload: {"e" => "node", "node" => "WORKTREE", "phase" => "start", "attempt_id" => wt_attempt, "iteration" => 1})
    run.store.artifact_log.store(Giraffe::LocalStore.sibling(run.path, ".artifacts.jsonl"),
                                 execution_path: run.path, run_id: run.id, session: run.state["session"],
                                 metadata: {"family" => "worktree_manifest", "node" => "WORKTREE", "attempt_id" => wt_attempt,
                                            "producer" => "worktree", "perspective" => "automated_check", "input_sha" => base,
                                            "candidate_sha" => nil, "wake_id" => nil, "covered_outcomes" => [], "content_type" => "application/json"},
                                 content: JSON.generate("branch" => "giraffe/demo-1", "base_sha" => base))
    run.store.event_log.emit(run.path, run_id: run.id, session: run.state["session"],
                             payload: {"e" => "node", "node" => "WORKTREE", "phase" => "done", "attempt_id" => wt_attempt, "iteration" => 1})

    File.write(File.join(wt, "app.rb"), "puts 'a'\nputs 'b'\nputs 'c'\n")
    system("git", "-C", wt, "add", "app.rb", exception: true)
    system("git", "-C", wt, "commit", "-q", "-m", "update", exception: true)

    observed = read(run.id).fetch("run")
    summary = observed.fetch("worktree_summary")
    assert_equal "giraffe/demo-1", summary.fetch("branch")
    assert_equal 1, summary.fetch("commit_count")
    assert_equal false, summary.fetch("dirty")
    assert_equal "1 file changed, +2 -0", summary.fetch("summary")
    assert_equal [{"path" => "app.rb", "insertions" => 2, "deletions" => 0}], summary.fetch("files")
    refute_includes JSON.generate(summary), @dir
  end

  def test_catalog_discovers_managed_restored_runs_and_control_restore_is_idempotent
    run = start
    restored_root = File.join(@root, "restored")
    FileUtils.mkdir_p(restored_root)
    dest = File.join(restored_root, run.id)
    FileUtils.mv(run.directory, dest)
    File.write(File.join(dest, "run.inspected.json"), JSON.generate("read_only" => true))

    observed = read(run.id)
    row = observed.fetch("runs").find { |r| r["run_id"] == run.id }
    assert_equal true, row["restored"]
    assert_equal true, observed.dig("run", "inspection", "read_only")

    reply = Giraffe::Control::Restore.new(@config).call({"action" => "restore", "run_id" => run.id, "context" => "+team/proj"})
    assert_equal({"status" => "restored", "run_id" => run.id, "already_restored" => true}, reply)
    assert_raises(Giraffe::Control::Refusal) do
      Giraffe::Control::Restore.new(@config).call({"action" => "restore", "run_id" => run.id, "context" => "../escape"})
    end
  end

  def test_projects_workflow_revision_chain_and_diffs_for_mid_run_edits
    snap1 = Giraffe::Workflows::Library.new(@config).resolve("default")
    run = Giraffe::Run.start(@config.pinned(snap1), ticket: {"id" => "DEMO-1", "title" => "A greeting", "description" => "Desc"})
    Giraffe::Workflows::Revision.confirm!(run, actor: "alice", request_id: SecureRandom.uuid,
                                               node_type: "approval", before: "PUBLISH", expected_revision: 1)

    observed = read(run.id).fetch("run")
    assert_equal 2, observed.fetch("workflow_revision_id")
    revisions = observed.fetch("workflow_revisions")
    assert_equal [1, 2], revisions.map { |r| r["id"] }
    assert_equal "initial", revisions.first["kind"]
    assert_equal "insertion", revisions.last["kind"]
    assert_equal "alice", revisions.last["actor"]
    assert_equal 1, revisions.last["parent_revision_id"]
    assert_equal "PUBLISH", revisions.last.dig("insertion_point", "before")
    assert_equal 1, revisions.last["added_nodes"].size
    assert_equal "approval", revisions.last.dig("added_nodes", 0, "kind")
  end
end
