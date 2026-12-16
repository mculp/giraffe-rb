# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "../lib/giraffe/control"
require_relative "../lib/giraffe/project/child_launcher"

class ProjectChildLauncherTest < Minitest::Test
  Launcher = Giraffe::Project::ChildLauncher

  def setup
    @dir = Dir.mktmpdir("giraffe child launch ")
    base = Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => @dir, "runs_dir" => File.join(@dir, "runs"), "github_repo" => "example/app",
      "checks" => [["true"]], "spec_command" => ["ruby", "{spec}"]
    )
    @config = Giraffe::Config.new(base)
    @parent = Giraffe::Run.start(@config, ticket: {"id" => "PROJ", "title" => "p"}, deferred: true, kind: "milestone")
    @spawned = []
  end

  def teardown = FileUtils.remove_entry(@dir)

  def ticket = {"id" => "GIR-2", "title" => "t"}
  def spawner = ->(child, revision, initial:) { @spawned << [child.id, revision, initial] }
  def launcher(fake = spawner) = Launcher.new(Giraffe::Run.load(@parent.path), launcher: fake)
  def run_dirs = Dir.children(File.join(@dir, "runs"))

  def test_launch_records_intent_creates_child_and_hands_off_once
    result = launcher.launch(node: "GIR-2", ticket: ticket)
    assert result["launched"]
    reloaded = Giraffe::Run.load(@parent.path)
    record = reloaded.state["children"]["GIR-2"]
    assert_equal result["child_run_id"], record["child_run_id"]
    assert_equal "started", reloaded.state["child_launches"]["GIR-2"]
    child = Giraffe::Run.load(File.join(@dir, "runs", record["child_run_id"], "run.jsonl"))
    assert_equal ["issue", @parent.id], child.state.values_at("kind", "parent_run_id")
    assert_equal [[record["child_run_id"], nil, true]], @spawned
  end

  def test_repeated_tick_launches_one_child
    first = launcher.launch(node: "GIR-2", ticket: ticket)
    again = launcher.launch(node: "GIR-2", ticket: ticket)
    refute again["launched"]
    assert_equal first["child_run_id"], again["child_run_id"]
    assert_equal 1, @spawned.size
    assert_equal 2, run_dirs.size # parent and one child
  end

  def test_crash_after_intent_before_spawn_reuses_child_id
    crash = ->(*_args, **_opts) { raise NoMemoryError, "simulated crash" }
    assert_raises(NoMemoryError) { launcher(crash).launch(node: "GIR-2", ticket: ticket) }
    state = Giraffe::Run.load(@parent.path).state
    intended = state["children"]["GIR-2"]["child_run_id"]
    assert_equal "intent", state["child_launches"]["GIR-2"]

    result = launcher.launch(node: "GIR-2", ticket: ticket)
    assert_equal intended, result["child_run_id"]
    assert result["launched"]
    assert_equal [intended], @spawned.map(&:first)
    assert_equal 2, run_dirs.size
  end

  def test_crash_after_child_created_reuses_existing_child_run
    crash = ->(*_args, **_opts) { raise NoMemoryError, "simulated crash" }
    assert_raises(NoMemoryError) { launcher(crash).launch(node: "GIR-2", ticket: ticket) }
    assert_equal 2, run_dirs.size # child was created before the crash
    launcher.launch(node: "GIR-2", ticket: ticket)
    assert_equal 2, run_dirs.size
    assert_equal 1, @spawned.size
  end

  def test_empty_child_directory_from_crash_is_recovered
    node = launcher
    id = nil
    # Intent only, then a stray empty directory as left by a crash inside RunCreation.
    @parent.lock { @parent.update(children: {"GIR-2" => {"child_run_id" => (id = SecureRandom.uuid), "request_id" => "r", "outcome" => nil}}, child_launches: {"GIR-2" => "intent"}) }
    FileUtils.mkdir_p(File.join(@dir, "runs", id))
    assert node.launch(node: "GIR-2", ticket: ticket)["launched"]
    assert_equal [id], @spawned.map(&:first)
  end

  def test_failed_handoff_is_recorded_and_not_retried
    failing = ->(*_args, **_opts) { raise Giraffe::Error, "background startup timed out" }
    result = launcher(failing).launch(node: "GIR-2", ticket: ticket)
    refute result["launched"]
    state = Giraffe::Run.load(@parent.path).state
    assert_equal "failed", state["child_launches"]["GIR-2"]
    assert_match(/timed out/, state["child_launch_errors"]["GIR-2"])
    launcher.launch(node: "GIR-2", ticket: ticket)
    assert_empty @spawned
    assert_equal 2, run_dirs.size
  end

  def test_reads_never_create_children
    launcher.launch(node: "GIR-2", ticket: ticket)
    3.times do
      run = Giraffe::Run.load(@parent.path)
      run.reload!
      assert_equal 1, Launcher.children(run).size
    end
    assert_equal 2, run_dirs.size
    assert_equal 1, @spawned.size
  end

  def test_stale_expected_revision_launches_nothing
    assert_raises(Giraffe::Error) { launcher.launch(node: "GIR-2", ticket: ticket, expected_revision: 999) }
    assert_empty @spawned
    assert_equal 1, run_dirs.size
  end

  def test_issue_run_cannot_launch_children
    issue = Giraffe::Run.start(@config, ticket: {"id" => "GIR-9", "title" => "i"}, deferred: true, kind: "issue")
    assert_raises(Giraffe::Error) { Launcher.new(issue, launcher: spawner).launch(node: "x", ticket: ticket) }
  end

  def test_records_outcomes_idempotently
    launcher.launch(node: "GIR-2", ticket: ticket)
    l = launcher
    assert_equal %w[draft_pr], l.record_outcome(node: "GIR-2", outcome: "draft_pr")
    revision = Giraffe::Run.load(@parent.path).state["revision"]
    l.record_outcome(node: "GIR-2", outcome: "draft_pr")
    assert_equal revision, Giraffe::Run.load(@parent.path).state["revision"]
    assert_equal %w[draft_pr parked], l.record_outcome(node: "GIR-2", outcome: "parked")
    assert_equal %w[draft_pr parked], Giraffe::Run.load(@parent.path).state["children"]["GIR-2"]["outcome"]
  end

  def test_rejects_unknown_outcome_and_unknown_node
    launcher.launch(node: "GIR-2", ticket: ticket)
    assert_raises(Giraffe::Error) { launcher.record_outcome(node: "GIR-2", outcome: "shipped") }
    assert_raises(Giraffe::Error) { launcher.record_outcome(node: "GIR-3", outcome: "merged") }
  end
end
