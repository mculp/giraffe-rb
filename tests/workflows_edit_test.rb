# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "../lib/giraffe/control"
require_relative "../lib/giraffe/workflows/edit"

module WorkflowsEditFixtures
  Edit = Giraffe::Workflows::Edit
  Invalid = Giraffe::Workflows::Invalid
  Conflict = Giraffe::Workflows::Conflict
  RUN_ID = "11111111-1111-4111-8111-111111111111"

  class FakeCoordinator
    attr_accessor :graph

    def initialize(path, graph:) = (@path, @graph = path, graph)

    def with_admission_lock
      File.open("#{path}.coordinator.lock", File::WRONLY | File::CREAT, 0o600) do |lock|
        lock.flock(File::LOCK_EX)
        yield graph
      end
    end

    private

    attr_reader :path
  end

  FakeRun = Struct.new(:store, :coordinator)

  def setup
    @dir = Dir.mktmpdir("giraffe edit ")
    @config = build_config
    @plan = Giraffe::Workflows::Library.new(config).resolve
    @draft_plan = Giraffe::Workflows::Library.new(config).resolve("giraffe-draft-pr")
  end

  def teardown = FileUtils.remove_entry(dir)

  private

  attr_reader :dir, :config, :plan, :draft_plan

  def build_config
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => dir, "runs_dir" => File.join(dir, "runs"), "github_repo" => "example/app",
      "checks" => [["true"]], "spec_command" => ["ruby", "{spec}"]))
  end

  def run_for(**changes)
    {"status" => "running", "snapshot" => plan, "revision" => 1,
     "attempts" => {"a1" => {"node" => "BUILD", "state" => "open"}}, "events" => []}.merge(changes.transform_keys(&:to_s))
  end

  def live_run(attempts: {"a1" => {"node" => "BUILD", "state" => "open"}}, events: [], snapshot: plan)
    path = File.join(dir, "run.jsonl")
    store = Giraffe::LocalStore.new(path: path, run_id: RUN_ID)
    store.append_state({"version" => 1, "run_id" => RUN_ID, "revision" => 1, "status" => "running", "config" => {"workflow_snapshot" => snapshot}})
    FakeRun.new(store, FakeCoordinator.new(path, graph: {"attempts" => attempts, "events" => events}))
  end

  def confirm(subject, request_id: "req-1", **opts) = Edit.confirm!(subject, actor: "operator", request_id: request_id, **opts)
end

# Journal safety, edit catalog, dry-run proposals, natural language parsing, and refusal cases.
class WorkflowsEditProposalTest < Minitest::Test
  include WorkflowsEditFixtures

  def test_the_journal_accepts_a_first_row_and_refuses_a_damaged_one_without_appending
    path = File.join(dir, "first.jsonl")
    store = Giraffe::LocalStore.new(path: path, run_id: RUN_ID)
    seen = nil
    store.append_state_after_read { |rows| seen = rows; {"revision" => 1} }
    assert_damaged_journal_refused(path, store: store, seen: seen)
  end

  def test_catalog_lists_all_types_with_requirements_and_reasons
    entries = Edit.catalog(run_for).to_h { |e| [e["kind"], e] }
    assert_equal [%w[approval question review check tool custom risk notes], ["prompt"], true, nil], [entries.keys, entries["approval"]["requires"], entries["approval"]["available"], entries["approval"]["reason"]]
    refute entries["check"]["available"]
    assert_match(/template/, entries["check"]["reason"])
    assert entries.values.all? { |e| e["can"].is_a?(String) && e["allowed_before"].is_a?(Array) }
  end

  def test_proposal_is_a_dry_run_with_the_expected_path_on_both_deliver_and_draft_workflows
    [plan, draft_plan].each { |workflow| assert_dry_run_proposal(workflow) }
    deliver = Edit.propose(run_for(snapshot: plan), node_type: "approval", before: "PUBLISH")
    assert_includes Edit.display_path(deliver), "Human Approval → Publish → CI Watch → Bot Feedback"
    assert_equal "Done", deliver["path"].last
  end

  def test_natural_language_matches_the_manual_proposal
    assert_equal Edit.propose(run_for, node_type: "approval", before: "PUBLISH"), Edit.propose_from_text(run_for, text: "Add a Human Approval gate before Publish")
    assert_equal({"node_type" => "approval", "before" => "PUBLISH"}, Edit.parse("add an approval gate before publish."))
    assert_raises(Invalid) { Edit.parse("remove the gate") }
    assert_raises(Invalid) { Edit.parse("Add a Banana gate before Publish") }
  end

  def test_refusals_leave_the_run_unchanged_for_every_route
    refusal_cases.each { |subject, pattern| assert_proposal_refused(subject, pattern: pattern) }
  end

  def test_duplicate_gate_stale_revision_and_other_types
    gated = run_for(snapshot: Edit.propose(run_for)["snapshot"], revision: 2)
    assert_match(/already sits/, assert_raises(Invalid) { Edit.propose(gated) }.message)
    assert_equal Giraffe::Workflows::Catalog::STALE, assert_raises(Conflict) { Edit.propose(run_for, node_type: "approval", expected_revision: 5) }.message
    assert Edit.propose(run_for, node_type: "approval", expected_revision: 1)
    assert_other_type_refusals
  end

  private

  def assert_damaged_journal_refused(path, store:, seen:)
    assert_equal [], seen
    journal = path.sub(/\.jsonl\z/, ".state.jsonl").tap { |file| File.open(file, "a") { |io| io.write('{"revision":') } }
    size = File.size(journal)
    assert_raises(Giraffe::Error) { store.append_state_after_read { {"revision" => 2} } }
    assert_equal size, File.size(journal)
  end

  def assert_dry_run_proposal(workflow)
    subject = run_for(snapshot: workflow)
    before = Marshal.load(Marshal.dump(subject))
    proposal = Edit.propose(subject, node_type: "approval", before: "PUBLISH")
    assert_equal [before, "proposed", false], [subject, proposal["status"], proposal["enforced"]]
    assert_proposal_snapshot_and_chain(proposal, workflow: workflow)
  end

  def assert_proposal_snapshot_and_chain(proposal, workflow:)
    assert_includes Edit.display_path(proposal), "Build → Verify → Human Approval → Publish"
    assert_equal "w-human-approval-before-publish", proposal["snapshot"]["steps"][proposal["snapshot"]["steps"].index("PUBLISH") - 1]
    marker = {"id" => 2, "parent_revision_id" => 1, "actor" => "op", "request_id" => "r", "run_id" => "r1", "insertion_point" => proposal["insertion_point"]}
    assert_equal 2, Giraffe::RunState.latest([{"version" => 1, "run_id" => "r1", "revision" => 1, "config" => {"workflow_snapshot" => workflow}}, {"version" => 1, "run_id" => "r1", "revision" => 2, "config" => {"workflow_snapshot" => proposal["snapshot"]}, "workflow_revision" => marker}])["revision"]
  end

  def refusal_cases
    {run_for(snapshot: draft_plan.merge("finish" => "VERIFY", "steps" => draft_plan["steps"] - ["PUBLISH"])) => /ends before/,
     run_for(attempts: {"p" => {"node" => "PUBLISH", "state" => "open"}}) => /too late/, run_for(attempts: {"p" => {"node" => "PUBLISH", "state" => "closed"}}) => /too late/,
     run_for(attempts: {"c" => {"node" => "CI-WATCH", "state" => "open"}}) => /too late/, run_for(events: [{"e" => "publish"}], attempts: {}) => /too late/,
     run_for(status: "cancelled") => /no longer change/, run_for(status: "unconfirmed") => /no longer change/,
     run_for(status: "draft_pr") => /no longer change/, run_for(status: "delivered") => /no longer change/}
  end

  def assert_proposal_refused(subject, pattern:)
    before = Marshal.load(Marshal.dump(subject))
    assert_match pattern, assert_raises(Invalid) { Edit.propose(subject, node_type: "approval") }.message
    assert_raises(Invalid) { Edit.propose_from_text(subject, text: "Add a Human Approval gate before Publish") }
    assert_equal before, subject
  end

  def assert_other_type_refusals
    assert_match(/template/, assert_raises(Invalid) { Edit.propose(run_for, node_type: "question") }.message)
    assert_match(/cannot be placed/, assert_raises(Invalid) { Edit.propose(run_for(attempts: {}), node_type: "check", before: "TRIAGE") }.message)
  end
end

# Live edit confirmation, idempotency, concurrency, locking, and harness save interleaving.
class WorkflowsEditConfirmTest < Minitest::Test
  include WorkflowsEditFixtures

  def test_confirm_appends_one_linked_revision_and_replays
    subject = live_run
    result = confirm(subject, expected_revision: 1)
    assert_equal ["accepted", true, 2], result.values_at("status", "enforced", "revision")
    assert_confirmed_rows(subject.store.read_states)
  end

  def test_confirm_is_idempotent_per_request_and_refuses_a_second_gate
    subject = live_run
    first, again = confirm(subject), confirm(subject)
    assert_equal [true, first["revision"], 2], [again["replayed"], again["revision"], subject.store.read_states.size]
    assert_match(/already sits/, assert_raises(Invalid) { confirm(subject, request_id: "req-2") }.message)
    assert_equal [true, 2], [assert_raises(Invalid) { confirm(subject, request_id: "req-1", node_type: "question") }.message.match?(/different change/), subject.store.read_states.size]
  end

  def test_concurrent_confirmations_on_the_same_base_revision_let_one_win
    subject = live_run
    outcomes = 4.times.map { |i| Thread.new { confirm_or_error(subject, request_id: "req-#{i}") } }.map(&:value)
    assert_equal [1, true, 2], [outcomes.count { |o| o.is_a?(Hash) }, outcomes.reject { |o| o.is_a?(Hash) }.all? { |e| e.is_a?(Conflict) }, subject.store.read_states.size]
    assert_equal 1, Giraffe::RunState.latest(subject.store.read_states)["config"]["workflow_snapshot"]["nodes"].count { |n| n["kind"] == "approval" }
  end

  def test_refused_confirmations_append_nothing_and_publish_first_means_too_late
    subject = live_run(attempts: {"p" => {"node" => "PUBLISH", "state" => "open"}})
    before = File.read(File.join(dir, "run.state.jsonl"))
    assert_too_late_refusals(subject, before: before)
    assert_stale_and_blank_actor_refusals(subject)
  end

  def test_harness_saves_racing_an_edit_keep_the_journal_loadable
    subject = live_run
    harness = Giraffe::Run.new(File.join(dir, "run.jsonl"), store: subject.store, state: subject.store.read_states.last)
    saver = Thread.new { 40.times { |i| harness.save!(harness.state.merge("status" => "step-#{i}")) } }
    result = (sleep(0.001); confirm(subject, request_id: "race-edit"))
    assert_raced_journal(subject, harness: harness, saver: saver, result: result)
  end

  def test_confirm_takes_the_coordinator_lock
    subject, held, release = live_run, Queue.new, Queue.new
    holder = Thread.new { subject.coordinator.with_admission_lock { held << true; release.pop } }
    held.pop
    worker = Thread.new { confirm(subject) }
    assert_locked_then_accepted(subject, release: release, holder: holder, worker: worker)
  end

  private

  def assert_confirmed_rows(rows)
    expected_marker = {"id" => 2, "parent_revision_id" => 1, "actor" => "operator", "request_id" => "req-1", "run_id" => RUN_ID, "insertion_point" => {"before" => "PUBLISH", "node_id" => "w-human-approval-before-publish"}}
    assert_equal [2, expected_marker, plan], [rows.size, rows.last["workflow_revision"], Giraffe::RunState.workflow_at(rows, position: 0)]
    assert_includes Giraffe::RunState.workflow_at(rows, position: 1)["steps"], "w-human-approval-before-publish"
    latest = Giraffe::RunState.latest(rows)["config"]["workflow_snapshot"]
    assert_equal ["PUBLISH", "DONE"], [latest["nodes"].find { |n| n["kind"] == "approval" }["before"], latest["steps"].last]
  end

  def confirm_or_error(subject, request_id:)
    confirm(subject, request_id: request_id, expected_revision: 1)
  rescue StandardError => error
    error
  end

  def assert_too_late_refusals(subject, before:)
    assert_match(/too late/, assert_raises(Invalid) { confirm(subject) }.message)
    subject.coordinator.graph = {"attempts" => {}, "events" => [{"e" => "publish"}]}
    assert_match(/too late/, assert_raises(Invalid) { confirm(subject, request_id: "req-2") }.message)
    assert_equal before, File.read(File.join(dir, "run.state.jsonl"))
  end

  def assert_stale_and_blank_actor_refusals(subject)
    subject.coordinator.graph = {"attempts" => {}, "events" => []}
    assert_equal Giraffe::Workflows::Catalog::STALE, assert_raises(Conflict) { confirm(subject, expected_revision: 9) }.message
    assert_raises(Invalid) { Edit.confirm!(subject, actor: "", request_id: "x") }
    assert_equal 1, subject.store.read_states.size
  end

  def assert_raced_journal(subject, harness:, saver:, result:)
    saver.join
    rows = subject.store.read_states
    assert_equal [rows.size.times.to_a, "accepted", 1], [rows.each_index.map { |i| rows[i]["revision"] - 1 }, result["status"], Giraffe::RunState.latest(rows)["config"]["workflow_snapshot"]["nodes"].count { |n| n["kind"] == "approval" }]
    harness.save!(harness.state.merge("status" => "after"))
    assert_equal result["revision"], Giraffe::RunState.workflow_chain(subject.store.read_states).last["id"]
  end

  def assert_locked_then_accepted(subject, release:, holder:, worker:)
    sleep 0.2
    assert_equal 1, subject.store.read_states.size
    release << true
    holder.join
    assert_equal "accepted", worker.value["status"]
  end
end
