# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "../lib/giraffe/control"
require_relative "../lib/giraffe/workflows/edit"

class WorkflowsEditTest < Minitest::Test
  Edit = Giraffe::Workflows::Edit
  Invalid = Giraffe::Workflows::Invalid
  Conflict = Giraffe::Workflows::Conflict
  RUN_ID = "11111111-1111-4111-8111-111111111111"

  def setup
    @dir = Dir.mktmpdir("giraffe edit ")
    @config = Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => @dir, "runs_dir" => File.join(@dir, "runs"), "github_repo" => "example/app",
      "checks" => [["true"]], "spec_command" => ["ruby", "{spec}"]
    ))
    @plan = Giraffe::Workflows::Library.new(@config).resolve
    @draft_plan = Giraffe::Workflows::Library.new(@config).resolve("giraffe-draft-pr")
  end

  def teardown = FileUtils.remove_entry(@dir)

  def run_for(**changes)
    {"status" => "running", "snapshot" => @plan, "revision" => 1,
     "attempts" => {"a1" => {"node" => "BUILD", "state" => "open"}}, "events" => []}.merge(changes.transform_keys(&:to_s))
  end

  def test_the_journal_accepts_a_first_row_and_refuses_a_damaged_one_without_appending
    path = File.join(@dir, "first.jsonl")
    store = Giraffe::LocalStore.new(path: path, run_id: RUN_ID)
    seen = nil
    store.append_state_after_read { |rows| seen = rows; {"revision" => 1} }
    assert_equal [], seen
    journal = path.sub(/\.jsonl\z/, ".state.jsonl")
    File.open(journal, "a") { |file| file.write('{"revision":') }
    size = File.size(journal)
    assert_raises(Giraffe::Error) { store.append_state_after_read { {"revision" => 2} } }
    assert_equal size, File.size(journal)
  end

  def test_catalog_lists_all_types_with_requirements_and_reasons
    entries = Edit.catalog(run_for).to_h { |e| [e["kind"], e] }
    assert_equal %w[approval question review check], entries.keys
    assert_equal ["prompt"], entries["approval"]["requires"]
    assert entries["approval"]["available"]
    assert_nil entries["approval"]["reason"]
    refute entries["check"]["available"]
    assert_match(/template/, entries["check"]["reason"])
    assert entries.values.all? { |e| e["can"].is_a?(String) && e["allowed_before"].is_a?(Array) }
  end

  def test_proposal_is_a_dry_run_with_the_expected_path_on_both_deliver_and_draft_workflows
    [@plan, @draft_plan].each do |plan|
      run = run_for(snapshot: plan)
      before = Marshal.load(Marshal.dump(run))
      proposal = Edit.propose(run, node_type: "approval", before: "PUBLISH")
      assert_equal before, run
      assert_equal "proposed", proposal["status"]
      refute proposal["enforced"]
      assert_includes Edit.display_path(proposal), "Build → Verify → Human Approval → Publish"
      publish_at = proposal["snapshot"]["steps"].index("PUBLISH")
      assert_equal "w-human-approval-before-publish", proposal["snapshot"]["steps"][publish_at - 1]
      marker = {"id" => 2, "parent_revision_id" => 1, "actor" => "op", "request_id" => "r", "run_id" => "r1",
                "insertion_point" => proposal["insertion_point"]}
      row = ->(rev, snap, extra = {}) { {"version" => 1, "run_id" => "r1", "revision" => rev, "config" => {"workflow_snapshot" => snap}}.merge(extra) }
      rows = [row.(1, plan), row.(2, proposal["snapshot"], "workflow_revision" => marker)]
      assert_equal 2, Giraffe::RunState.latest(rows)["revision"]
    end
    deliver = Edit.propose(run_for(snapshot: @plan), node_type: "approval", before: "PUBLISH")
    assert_includes Edit.display_path(deliver), "Human Approval → Publish → CI Watch → Bot Feedback"
    assert_equal "Done", deliver["path"].last
  end

  def test_natural_language_matches_the_manual_proposal
    manual = Edit.propose(run_for, node_type: "approval", before: "PUBLISH")
    assert_equal manual, Edit.propose_from_text(run_for, text: "Add a Human Approval gate before Publish")
    assert_equal({"node_type" => "approval", "before" => "PUBLISH"}, Edit.parse("add an approval gate before publish."))
    assert_raises(Invalid) { Edit.parse("remove the gate") }
    assert_raises(Invalid) { Edit.parse("Add a Banana gate before Publish") }
  end

  def test_refusals_leave_the_run_unchanged_for_every_route
    cases = {
      run_for(snapshot: @draft_plan.merge("finish" => "VERIFY", "steps" => @draft_plan["steps"] - ["PUBLISH"])) => /ends before/,
      run_for(attempts: {"p" => {"node" => "PUBLISH", "state" => "open"}}) => /too late/,
      run_for(attempts: {"p" => {"node" => "PUBLISH", "state" => "closed"}}) => /too late/,
      run_for(attempts: {"c" => {"node" => "CI-WATCH", "state" => "open"}}) => /too late/,
      run_for(events: [{"e" => "publish"}], attempts: {}) => /too late/,
      run_for(status: "cancelled") => /no longer change/,
      run_for(status: "unconfirmed") => /no longer change/,
      run_for(status: "draft_pr") => /no longer change/,
      run_for(status: "delivered") => /no longer change/
    }
    cases.each do |run, pattern|
      before = Marshal.load(Marshal.dump(run))
      error = assert_raises(Invalid) { Edit.propose(run, node_type: "approval") }
      assert_match pattern, error.message
      assert_raises(Invalid) { Edit.propose_from_text(run, text: "Add a Human Approval gate before Publish") }
      assert_equal before, run
    end
  end

  class FakeCoordinator
    attr_accessor :graph
    def initialize(path, graph) = (@path, @graph = path, graph)

    def with_admission_lock
      File.open("#{@path}.coordinator.lock", File::WRONLY | File::CREAT, 0o600) do |lock|
        lock.flock(File::LOCK_EX)
        yield graph
      end
    end
  end

  FakeRun = Struct.new(:store, :coordinator)

  def live_run(attempts: {"a1" => {"node" => "BUILD", "state" => "open"}}, events: [], plan: @plan)
    path = File.join(@dir, "run.jsonl")
    store = Giraffe::LocalStore.new(path: path, run_id: RUN_ID)
    store.append_state({"version" => 1, "run_id" => RUN_ID, "revision" => 1, "status" => "running",
                        "config" => {"workflow_snapshot" => plan}})
    FakeRun.new(store, FakeCoordinator.new(path, {"attempts" => attempts, "events" => events}))
  end

  def confirm(run, request_id = "req-1", **opts)
    Edit.confirm!(run, actor: "operator", request_id: request_id, **opts)
  end

  def test_confirm_appends_one_linked_revision_and_replays
    run = live_run
    result = confirm(run, expected_revision: 1)
    assert_equal "accepted", result["status"]
    assert result["enforced"]
    assert_equal 2, result["revision"]
    rows = run.store.read_states
    assert_equal 2, rows.size
    marker = rows.last["workflow_revision"]
    assert_equal({"id" => 2, "parent_revision_id" => 1, "actor" => "operator", "request_id" => "req-1", "run_id" => RUN_ID,
                  "insertion_point" => {"before" => "PUBLISH", "node_id" => "w-human-approval-before-publish"}}, marker)
    assert_equal @plan, Giraffe::RunState.workflow_at(rows, position: 0)
    assert_includes Giraffe::RunState.workflow_at(rows, position: 1)["steps"], "w-human-approval-before-publish"
    plan = Giraffe::RunState.latest(rows)["config"]["workflow_snapshot"]
    gate = plan["nodes"].find { |n| n["kind"] == "approval" }
    assert_equal "PUBLISH", gate["before"]
    assert_equal "DONE", plan["steps"].last
  end

  def test_confirm_is_idempotent_per_request_and_refuses_a_second_gate
    run = live_run
    first = confirm(run)
    again = confirm(run)
    assert again["replayed"]
    assert_equal first["revision"], again["revision"]
    assert_equal 2, run.store.read_states.size
    assert_match(/already sits/, assert_raises(Invalid) { confirm(run, "req-2") }.message)
    assert_match(/different change/, assert_raises(Invalid) { confirm(run, "req-1", node_type: "question") }.message)
    assert_equal 2, run.store.read_states.size
  end

  def test_concurrent_confirmations_on_the_same_base_revision_let_one_win
    run = live_run
    outcomes = 4.times.map { |i| Thread.new { confirm(run, "req-#{i}", expected_revision: 1) rescue $! } }.map(&:value)
    assert_equal 1, outcomes.count { |o| o.is_a?(Hash) }
    assert(outcomes.reject { |o| o.is_a?(Hash) }.all? { |e| e.is_a?(Conflict) })
    assert_equal 2, run.store.read_states.size
    assert_equal 1, Giraffe::RunState.latest(run.store.read_states)["config"]["workflow_snapshot"]["nodes"].count { |n| n["kind"] == "approval" }
  end

  def test_refused_confirmations_append_nothing_and_publish_first_means_too_late
    run = live_run(attempts: {"p" => {"node" => "PUBLISH", "state" => "open"}})
    journal = File.join(@dir, "run.state.jsonl")
    before = File.read(journal)
    assert_match(/too late/, assert_raises(Invalid) { confirm(run) }.message)
    run.coordinator.graph = {"attempts" => {}, "events" => [{"e" => "publish"}]}
    assert_match(/too late/, assert_raises(Invalid) { confirm(run, "req-2") }.message)
    assert_equal before, File.read(journal)
    run.coordinator.graph = {"attempts" => {}, "events" => []}
    stale = assert_raises(Conflict) { confirm(run, expected_revision: 9) }
    assert_equal Giraffe::Workflows::Catalog::STALE, stale.message
    assert_raises(Invalid) { Edit.confirm!(run, actor: "", request_id: "x") }
    assert_equal 1, run.store.read_states.size
  end

  # The harness saves state on every step while an edit lands. Every row must
  # continue from the revision in force, and the journal must always replay.
  def test_harness_saves_racing_an_edit_keep_the_journal_loadable
    run = live_run
    harness = Giraffe::Run.new(File.join(@dir, "run.jsonl"), store: run.store, state: run.store.read_states.last)
    saver = Thread.new { 40.times { |i| harness.save!(harness.state.merge("status" => "step-#{i}")) } }
    sleep 0.001
    result = confirm(run, "race-edit")
    saver.join
    rows = run.store.read_states
    assert_equal rows.size.times.to_a, rows.each_index.map { |i| rows[i]["revision"] - 1 }
    latest = Giraffe::RunState.latest(rows)
    assert_equal 1, latest["config"]["workflow_snapshot"]["nodes"].count { |n| n["kind"] == "approval" }
    assert_equal "accepted", result["status"]
    harness.save!(harness.state.merge("status" => "after"))
    assert_equal result["revision"], Giraffe::RunState.workflow_chain(run.store.read_states).last["id"]
  end

  def test_confirm_takes_the_coordinator_lock
    run = live_run
    held = Queue.new
    release = Queue.new
    holder = Thread.new do
      run.coordinator.with_admission_lock { held << true; release.pop }
    end
    held.pop
    worker = Thread.new { confirm(run) }
    sleep 0.2
    assert_equal 1, run.store.read_states.size
    release << true
    holder.join
    assert_equal "accepted", worker.value["status"]
  end

  def test_duplicate_gate_stale_revision_and_other_types
    first = Edit.propose(run_for)
    gated = run_for(snapshot: first["snapshot"], revision: 2)
    assert_match(/already sits/, assert_raises(Invalid) { Edit.propose(gated) }.message)
    err = assert_raises(Conflict) { Edit.propose(run_for, node_type: "approval", expected_revision: 5) }
    assert_equal Giraffe::Workflows::Catalog::STALE, err.message
    assert Edit.propose(run_for, node_type: "approval", expected_revision: 1)
    assert_match(/template/, assert_raises(Invalid) { Edit.propose(run_for, node_type: "question") }.message)
    assert_match(/cannot be placed/, assert_raises(Invalid) { Edit.propose(run_for(attempts: {}), node_type: "check", before: "TRIAGE") }.message)
  end
end
