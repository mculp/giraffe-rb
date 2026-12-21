# frozen_string_literal: true

require "minitest/autorun"
require "minitest/mock"
require "tmpdir"
require_relative "../lib/giraffe/control"
require_relative "../lib/giraffe/project/child_launcher"
require_relative "../lib/giraffe/controller/background"

module ProjectChildLauncherFixtures
  Launcher = Giraffe::Project::ChildLauncher

  def setup
    @dir = Dir.mktmpdir("giraffe child launch ")
    @config = build_config
    @parent = Giraffe::Run.start(config, ticket: {"id" => "PROJ", "title" => "p"}, deferred: true, kind: "milestone")
    @spawned = []
  end

  def teardown = FileUtils.remove_entry(dir)

  private

  attr_reader :dir, :config, :parent, :spawned

  def build_config
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => dir, "runs_dir" => File.join(dir, "runs"), "github_repo" => "example/app",
      "checks" => [["true"]], "spec_command" => ["ruby", "{spec}"]))
  end

  def ticket = {"id" => "GIR-2", "title" => "t"}
  def spawner = ->(child, revision, initial:) { spawned << [child.id, revision, initial] }
  def launcher(fake = spawner) = Launcher.new(Giraffe::Run.load(parent.path), launcher: fake)
  def run_dirs = Dir.children(File.join(dir, "runs"))
  def reloaded_parent = Giraffe::Run.load(parent.path)

  def record_background_calls
    calls = []
    originals = stub_background(calls)
    yield(Launcher::BACKGROUND_LAUNCH).then { calls }
  ensure
    originals.each { |name, original| Giraffe::Background.define_singleton_method(name, original) }
  end

  def stub_background(calls)
    %i[launch_initial launch].to_h do |name|
      original = Giraffe::Background.method(name)
      Giraffe::Background.define_singleton_method(name) { |_run, revision:| calls << [name, revision] }
      [name, original]
    end
  end
end

# Child launch intent recording, idempotency, and crash recovery.
class ProjectChildLauncherTest < Minitest::Test
  include ProjectChildLauncherFixtures

  def test_launch_records_intent_creates_child_and_hands_off_once
    result = launcher.launch(node: "GIR-2", ticket: ticket)
    assert result["launched"]
    record = assert_started_parent_record(result)
    child = Giraffe::Run.load(File.join(dir, "runs", record["child_run_id"], "run.jsonl"))
    assert_equal [["issue", parent.id], [[record["child_run_id"], nil, true]]], [child.state.values_at("kind", "parent_run_id"), spawned]
  end

  def test_default_launcher_dispatches_initial_launch_to_background
    calls = []
    Giraffe::Background.stub(:launch_initial, ->(_run, revision:) { calls << revision }) do
      assert Launcher.new(Giraffe::Run.load(parent.path)).launch(node: "GIR-2", ticket: ticket)["launched"]
    end
    assert_equal [[nil], "started"], [calls, reloaded_parent.state["child_launches"]["GIR-2"]]
  end

  def test_default_launcher_dispatches_non_initial_launch_with_revision
    calls = []
    Giraffe::Background.stub(:launch, ->(_run, revision:) { calls << [:launch, revision] }) do
      Launcher::BACKGROUND_LAUNCH.call(parent, 7, initial: false)
    end
    assert_equal [[:launch, 7]], calls
  end

  def test_real_default_launcher_initial_calls_only_launch_initial
    calls = record_background_calls { |default| default.call(parent, nil, initial: true) }
    assert_equal [[:launch_initial, nil]], calls
  end

  def test_real_default_launcher_non_initial_calls_only_launch_with_revision
    calls = record_background_calls { |default| default.call(parent, 4, initial: false) }
    assert_equal [[:launch, 4]], calls
  end

  def test_launch_without_injected_launcher_records_started_not_failed
    calls = record_background_calls do
      assert Launcher.new(Giraffe::Run.load(parent.path)).launch(node: "GIR-2", ticket: ticket)["launched"]
    end
    state = reloaded_parent.state
    assert_equal [[[:launch_initial, nil]], "started", nil], [calls, state["child_launches"]["GIR-2"], state.dig("child_launch_errors", "GIR-2")]
  end

  def test_repeated_tick_launches_one_child
    first = launcher.launch(node: "GIR-2", ticket: ticket)
    again = launcher.launch(node: "GIR-2", ticket: ticket)
    refute again["launched"]
    assert_equal [first["child_run_id"], 1, 2], [again["child_run_id"], spawned.size, run_dirs.size]
  end

  def test_crash_after_intent_before_spawn_reuses_child_id
    intended = trigger_spawn_crash
    result = launcher.launch(node: "GIR-2", ticket: ticket)
    assert_equal [intended, true], result.values_at("child_run_id", "launched")
    assert_equal [[intended], 2], [spawned.map(&:first), run_dirs.size]
  end

  def test_crash_after_child_created_reuses_existing_child_run
    crash = ->(*_args, **_opts) { raise NoMemoryError, "simulated crash" }
    assert_raises(NoMemoryError) { launcher(crash).launch(node: "GIR-2", ticket: ticket) }
    assert_equal 2, run_dirs.size
    launcher.launch(node: "GIR-2", ticket: ticket)
    assert_equal [2, 1], [run_dirs.size, spawned.size]
  end

  def test_empty_child_directory_from_crash_is_recovered
    id = SecureRandom.uuid
    parent.lock { parent.update(children: {"GIR-2" => {"child_run_id" => id, "request_id" => "r", "outcome" => nil}}, child_launches: {"GIR-2" => "intent"}) }
    FileUtils.mkdir_p(File.join(dir, "runs", id))
    assert launcher.launch(node: "GIR-2", ticket: ticket)["launched"]
    assert_equal [id], spawned.map(&:first)
  end

  private

  def assert_started_parent_record(result)
    reloaded = reloaded_parent
    record = reloaded.state["children"]["GIR-2"]
    assert_equal [result["child_run_id"], "started"], [record["child_run_id"], reloaded.state["child_launches"]["GIR-2"]]
    record
  end

  def trigger_spawn_crash
    crash = ->(*_args, **_opts) { raise NoMemoryError, "simulated crash" }
    assert_raises(NoMemoryError) { launcher(crash).launch(node: "GIR-2", ticket: ticket) }
    state = reloaded_parent.state
    assert_equal "intent", state["child_launches"]["GIR-2"]
    state["children"]["GIR-2"]["child_run_id"]
  end
end

# Failed handoffs, read-only queries, revision checks, and idempotent outcome recording.
class ProjectChildLauncherOutcomesTest < Minitest::Test
  include ProjectChildLauncherFixtures

  def test_failed_handoff_is_recorded_and_not_retried
    failing = ->(*_args, **_opts) { raise Giraffe::Error, "background startup timed out" }
    refute launcher(failing).launch(node: "GIR-2", ticket: ticket)["launched"]
    assert_failed_launch_state
    launcher.launch(node: "GIR-2", ticket: ticket)
    assert_equal [[], 2], [spawned, run_dirs.size]
  end

  def test_reads_never_create_children
    launcher.launch(node: "GIR-2", ticket: ticket)
    3.times { assert_equal 1, Launcher.children(reloaded_parent.reload!).size }
    assert_equal [2, 1], [run_dirs.size, spawned.size]
  end

  def test_stale_expected_revision_launches_nothing
    assert_raises(Giraffe::Error) { launcher.launch(node: "GIR-2", ticket: ticket, expected_revision: 999) }
    assert_equal [[], 1], [spawned, run_dirs.size]
  end

  def test_issue_run_cannot_launch_children
    issue = Giraffe::Run.start(config, ticket: {"id" => "GIR-9", "title" => "i"}, deferred: true, kind: "issue")
    assert_raises(Giraffe::Error) { Launcher.new(issue, launcher: spawner).launch(node: "x", ticket: ticket) }
  end

  def test_records_outcomes_idempotently
    launcher.launch(node: "GIR-2", ticket: ticket)
    active = launcher
    assert_equal %w[draft_pr], active.record_outcome(node: "GIR-2", outcome: "draft_pr")
    assert_idempotent_second_record(active)
    assert_equal [%w[draft_pr parked], %w[draft_pr parked]], [active.record_outcome(node: "GIR-2", outcome: "parked"), reloaded_parent.state["children"]["GIR-2"]["outcome"]]
  end

  def test_rejects_unknown_outcome_and_unknown_node
    launcher.launch(node: "GIR-2", ticket: ticket)
    assert_raises(Giraffe::Error) { launcher.record_outcome(node: "GIR-2", outcome: "shipped") }
    assert_raises(Giraffe::Error) { launcher.record_outcome(node: "GIR-3", outcome: "merged") }
  end

  private

  def assert_failed_launch_state
    state = reloaded_parent.state
    assert_equal "failed", state["child_launches"]["GIR-2"]
    assert_match(/timed out/, state["child_launch_errors"]["GIR-2"])
  end

  def assert_idempotent_second_record(active)
    revision = reloaded_parent.state["revision"]
    active.record_outcome(node: "GIR-2", outcome: "draft_pr")
    assert_equal revision, reloaded_parent.state["revision"]
  end
end
