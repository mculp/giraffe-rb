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
