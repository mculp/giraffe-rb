# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "../lib/giraffe/observer"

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
    Giraffe::Run.start(@config, ticket)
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

  def test_selected_adopted_run_shows_only_the_pr_identity_and_pins
    pins = {"repository" => "example/app", "number" => 42, "base_sha" => "b" * 40, "head_sha" => "a" * 40}
    config = Giraffe::Config.new(@config.data.merge("base" => pins["head_sha"]), resolved: true)
    plan = Giraffe::Workflows::Library.new(config).resolve("adopt-pr")
    ticket = {"id" => "PR-42", "title" => "A greeting", "description" => "Private discussion",
              "pull_request" => pins.merge("head_ref" => "private-topic")}
    run = Giraffe::Run.start(config.pinned(plan), ticket)
    snapshot = read(run.id)
    assert_equal pins, snapshot.dig("run", "ticket", "pull_request")
    assert_nil snapshot.dig("run", "publication")
    refute_match(/Private discussion|private-topic/, JSON.generate(snapshot))
  end

  def test_cursor_and_metadata_progress_independently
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
    assert_empty parked["events"]
    assert_operator parked["revision"], :>, result["revision"]
    assert_equal "waiting_for_answers", parked["nodes"].find { |node| node["id"] == "TRIAGE" }["status"]
    assert_equal "Which greeting?", parked["questions"].first["text"]
    assert_raises(Giraffe::Error) { read(run.id, after: 999) }
    assert_raises(Giraffe::Error) { read(run.id, after: -1) }
  end

  def test_a_long_tail_record_does_not_hide_an_active_run
    run = start
    run.checkpoint("large", "x" * 200_000)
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
end
