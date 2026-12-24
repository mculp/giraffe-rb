# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/project_driver_helpers"

# Project review, start idempotency, observer hierarchy, CLI preview/dry-run, and Temper schema checks.
class ProjectDriverAndControlTest < Minitest::Test
  include ProjectDriverFixtures

  def test_review_start_pin_tick_and_observe_end_to_end
    review, started = start_project
    assert_review_and_retry(review, started: started)
    assert_observed_project(started["run_id"])
    ms1_id = advance_project_ticks(started["run_id"])
    assert_observed_milestone(ms1_id, project_id: started["run_id"])
  end

  def test_unschedulable_project_with_cycle_or_missing_link_is_refused_on_start
    bad = sample_project(blockers: [{"blocker" => "ISS-1", "blocked" => "ISS-2"}, {"blocker" => "ISS-2", "blocked" => "ISS-1"}, {"blocker" => "EXT-9", "blocked" => "ISS-3"}])
    review = Giraffe::Control::ProjectReview.new(config, input: {"action" => "review", "project" => bad}, launcher: spawner).call
    assert_unschedulable_review(review)
    error = assert_raises(Giraffe::Control::Refusal) { Giraffe::Control::ProjectReview.new(config, input: start_input(bad, review: review), launcher: spawner).call }
    assert_equal ["project_unschedulable", []], [error.message, spawned]
  end

  def test_cli_project_preview_and_dry_run_refusal_on_project_start
    file = File.join(dir, "project.json").tap { |path| File.write(path, JSON.generate(sample_project)) }
    assert_cli_preview(file)
    assert_cli_dry_run_refusal(file)
  end

  def test_pre_upgrade_run_keeps_orca_controls_without_project_cap_keys
    legacy = Giraffe::Run.start(config, ticket: {"id" => "OLD-1", "title" => "Pre-upgrade issue"}, deferred: true)
    legacy.update(config: legacy.state["config"].except("max_active_milestones", "max_active_issues", "per_milestone_cap"), status: "paused")
    actions = Giraffe::Control::RunCommands.new(config).available(legacy, snapshot: Giraffe::GraphView.new(legacy).snapshot)
    assert_includes actions, "resume"
    assert_includes actions, "cancel"
  end

  def test_hierarchy_checkpoints_satisfy_enforcing_temper_harness_schema
    _review, started = start_project
    project, milestone, issue, = load_project_trio(started["run_id"])
    schemer = JSONSchemer.schema(PrGraph::Shapes.build.fetch(PrGraph::Shapes::HARNESS))
    [project, milestone, issue].each { |item| assert_temper_checkpoint(item, schemer: schemer) }
  end

  private

  def assert_review_and_retry(review, started:)
    assert_equal [true, "Platform Rollout", true, "accepted"], [review["project_graph"]["schedulable"], review["ticket"]["title"], review["project_graph"]["issues"].none? { |i| i.key?("description") }, started["status"]]
    before_spawn = spawned.dup
    retry_reply = Giraffe::Control::ProjectReview.new(config, input: start_input(sample_project, review: review), launcher: spawner).call
    assert_equal [started["run_id"], before_spawn], [retry_reply["run_id"], spawned]
  end

  def assert_observed_project(project_id)
    before = spawned.dup
    run_view = Giraffe::Observer.new(runs_dir).read(project_id)["run"]
    assert_equal ["project", true, before], [run_view["kind"], run_view["pinned_snapshot"]["intact"], spawned]
    ms1, ms2 = %w[MS-1 MS-2].map { |id| run_view["children"].find { |c| c["node"] == id } }
    assert_equal ["Foundation", "Launch", "not_started"], [ms1["title"], ms2["title"], ms2["run_state"]]
  end

  def advance_project_ticks(project_id)
    project_run, ms1_run, iss1, iss2 = load_project_trio(project_id)
    assert_equal "Must preserve export format v2", iss1.state.dig("ticket", "description")
    iss1.update(status: "draft_pr")
    iss2.update(status: "paused", error: "fix limit reached")
    ms1_run.id.tap { assert_merge_unlock_ticks(project_run, ms1_run: ms1_run) }
  end

  def assert_merge_unlock_ticks(project_run, ms1_run:)
    tick2 = Giraffe::Project::Driver.new(project_run, launcher: spawner).tick
    assert_equal [%w[start_milestone start_issue], "ISS-4"], [tick2["decisions"].map { |d| d["action"] }, tick2["decisions"].last["issue"]]
    assert_match(/requires merged/, tick2["waiting_on"]["ISS-3"].first)
    Giraffe::Project::ChildLauncher.new(ms1_run.reload!, launcher: spawner).record_outcome(node: "ISS-1", outcome: "merged")
    assert_equal ["ISS-3"], Giraffe::Project::Driver.new(project_run.reload!, launcher: spawner).tick["decisions"].map { |d| d["issue"] }
  end

  def assert_observed_milestone(ms1_id, project_id:)
    before = spawned.dup
    ms1_view = Giraffe::Observer.new(runs_dir).read(ms1_id)["run"]
    assert_equal ["milestone", project_id, 1, ["1 issue is parked"]], [ms1_view["kind"], ms1_view["parent_run_id"], ms1_view["needs_attention"]["count"], ms1_view["needs_attention"]["summary"]]
    assert_equal before, spawned
  end

  def assert_unschedulable_review(review)
    refute review["project_graph"]["schedulable"]
    refute_empty review["project_graph"]["cycles"]
    refute_empty review["project_graph"]["missing_links"]
  end

  def assert_cli_preview(file)
    bin = File.expand_path("../bin/giraffe", __dir__)
    out, err, status = Open3.capture3(RbConfig.ruby, bin, "project_preview", "--project-file", file)
    assert status.success?, err
    assert_equal [true, 2], [JSON.parse(out)["schedulable"], JSON.parse(out)["milestones"].size]
  end

  def assert_cli_dry_run_refusal(file)
    cfg_file = File.join(dir, "dry.json").tap { |path| File.write(path, JSON.generate(config.data.merge("dry_run" => true))) }
    _out, err, status = Open3.capture3(RbConfig.ruby, File.expand_path("../bin/giraffe", __dir__), "project_start", "--config", cfg_file, "--project-file", file)
    refute status.success?
    assert_match(/dry run/, err)
    refute File.exist?(runs_dir)
  end

  def assert_temper_checkpoint(item, schemer:)
    errors = schemer.validate(Giraffe::MirrorScrub.state(item.state).except("workflow_revision")).to_a
    assert_empty errors, "expected #{item.state['kind']} checkpoint to pass Temper schema: #{errors.map { |e| e['error'] }}"
  end
end

# PR merge reader, approval gate unlocking, cancellation propagation, and payload size boundaries.
class ProjectDriverUnlockAndLimitsTest < Minitest::Test
  include ProjectDriverFixtures

  def test_merged_pr_reader_unlocks_dependent_without_manual_record_outcome
    _review, started = start_project
    project, ms1, iss1, iss2 = load_project_trio(started["run_id"])
    iss2.update(status: "paused", error: "waiting")
    iss1.update(status: "draft_pr")
    assert_merged_pr_unlocks(project, ms1: ms1, iss1: iss1)
  end

  def test_approved_gate_decision_unlocks_approved_dependency
    approval_cfg = Giraffe::Config.new(config.data.merge("workflow" => {"name" => "Gated", "nodes" => [{"id" => "w-approve-publish", "kind" => "approval", "name" => "Approve", "before" => "PUBLISH", "after" => [], "prompt" => "Approve?"}]}))
    _review, started = start_project(sample_project(blockers: [{"blocker" => "ISS-1", "blocked" => "ISS-3", "required" => "approved"}]), cfg: approval_cfg)
    project, ms1, iss1, iss2 = load_project_trio(started["run_id"])
    iss2.update(status: "paused", error: "parked")
    assert_approved_gate_unlocks(project, ms1: ms1, iss1: iss1)
  end

  def test_cancelled_project_refuses_tick_and_launches_nothing
    _review, started = start_project
    project, _ms1, _iss1, iss2 = load_project_trio(started["run_id"])
    iss2.update(status: "delivered")
    project.cancel
    assert_cancelled_project_refusals(project)
  end

  def test_cancelled_milestone_skips_its_remaining_issues_and_starts_independent_work
    _review, started = start_project(milestone_cancel_data, cfg: Giraffe::Config.new(config.data.merge("max_active_issues" => 1)))
    project = load_child(started["run_id"])
    ms1 = load_child(project.state["children"]["MS-1"]["child_run_id"]).tap(&:cancel)
    load_child(ms1.state["children"]["GIR-1"]["child_run_id"]).update(status: "delivered")
    assert_cancelled_milestone_tick(project)
  end

  def test_large_project_over_512kib_review_and_non_project_payload_over_512kib_refused
    cfg_path = File.join(dir, "giraffe.json").tap { |path| File.write(path, JSON.generate(config.data)) }
    assert_large_review_and_start(cfg_path, large: large_project(body_bytes: 28_000, char: "x"))
    assert_too_large_refused(cfg_path)
    assert_raises(Giraffe::Control::Refusal) { Giraffe::Control.read(cfg_path, input: StringIO.new(JSON.generate({"action" => "observe", "padding" => "y" * (Giraffe::Control::MAX_BYTES + 100)}))) }
  end

  private

  def assert_merged_pr_unlocks(project, ms1:, iss1:)
    ProjectPublishManifestWriter.new(iss1, sha: "a" * 40, pr: 42).write
    adapter = ->(name, num) { name == "example/app" && num == 42 ? {"state" => "MERGED", "headRefOid" => "a" * 40} : {"state" => "OPEN"} }
    tick = Giraffe::Project::Driver.new(project.reload!, launcher: spawner, pr_adapter: adapter).tick
    assert_includes tick["decisions"].select { |d| d["action"] == "start_issue" }.map { |d| d["issue"] }, "ISS-3"
    assert_includes ms1.reload!.state["children"]["ISS-1"]["outcome"], "merged"
  end

  def assert_approved_gate_unlocks(project, ms1:, iss1:)
    accept_approval_gate(iss1)
    tick = Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick
    assert_includes tick["decisions"].select { |d| d["action"] == "start_issue" }.map { |d| d["issue"] }, "ISS-3"
    assert_includes ms1.reload!.state["children"]["ISS-1"]["outcome"], "approved"
  end

  def accept_approval_gate(iss1)
    node = iss1.workflow["nodes"].find { |n| n["id"] == "w-approve-publish" }
    subject = Giraffe::Workflows::Progress.new(state: iss1.state, graph: iss1.coordinator.recorded_view(verify_blobs: false).fetch("state")).subject(node)
    iss1.update(status: "waiting_for_answers", questions: [{"id" => "workflow-w-approve-publish", "kind" => "approval", "role" => "Approve", "text" => "Approve?", "node_id" => "w-approve-publish"}],
                runtime: {"workflow_progress" => {"w-approve-publish" => {"subject" => subject, "approval_id" => "workflow-w-approve-publish", "status" => "waiting_for_answers", "attempt_id" => open_approval_attempt(iss1), "iteration" => 1}}})
    Giraffe::Workflows::Approval.new(iss1, id: "workflow-w-approve-publish", actor: "tester").accept!
  end

  def open_approval_attempt(iss1)
    SecureRandom.uuid.tap { |id| iss1.coordinator.open_added_node("w-approve-publish", attempt_id: id) }
  end

  def assert_cancelled_project_refusals(project)
    before = spawned.dup
    assert_raises(Giraffe::Cancelled) { Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick }
    assert_raises(Giraffe::Control::Refusal) { Giraffe::Control.new(config).call({"action" => "project_tick", "id" => project.id}) }
    assert_equal before, spawned
  end

  def milestone_cancel_data
    {"project" => {"id" => "proj-cancel-ms", "name" => "Milestone Cancel"}, "blockers" => [],
     "milestones" => [{"id" => "MS-1", "name" => "One", "issue_ids" => %w[GIR-1 GIR-2]}, {"id" => "MS-2", "name" => "Two", "issue_ids" => %w[GIR-3]}],
     "issues" => [{"id" => "GIR-1", "title" => "First", "milestone_id" => "MS-1"}, {"id" => "GIR-2", "title" => "Second", "milestone_id" => "MS-1"}, {"id" => "GIR-3", "title" => "Independent", "milestone_id" => "MS-2"}]}
  end

  def assert_cancelled_milestone_tick(project)
    tick = Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick
    assert_equal [%w[start_milestone start_issue], "GIR-3", ["milestone MS-1 is cancelled"]],
                 [tick["decisions"].map { |d| d["action"] }, tick["decisions"].last["issue"], tick["waiting_on"]["GIR-2"]]
  end

  def large_project(body_bytes:, char:)
    {"project" => {"id" => "proj-big", "name" => "Large Specs"}, "blockers" => [],
     "milestones" => [{"id" => "MS-1", "name" => "All", "issue_ids" => (1..20).map { |n| "BIG-#{n}" }}],
     "issues" => (1..20).map { |n| {"id" => "BIG-#{n}", "title" => "Issue #{n}", "description" => char * body_bytes, "milestone_id" => "MS-1"} }}
  end

  def assert_large_review_and_start(cfg_path, large:)
    json = JSON.generate({"action" => "review", "project" => large})
    assert_operator json.bytesize, :>, Giraffe::Control::MAX_BYTES
    reply = Giraffe::Control.read(cfg_path, input: StringIO.new(json))
    assert_equal [true, 20, true], [reply["project_graph"]["schedulable"], reply["project_graph"]["issues"].size, reply["project_graph"]["issues"].none? { |i| i.key?("description") }]
    assert_large_pin_start(large, reply: reply)
  end

  def assert_large_pin_start(large, reply:)
    started = Giraffe::Control::ProjectReview.new(config, input: start_input(large, review: reply), launcher: spawner).call
    assert_equal ["accepted", true], [started["status"], Giraffe::Project::PinnedSnapshot.read(load_child(started["run_id"]))["intact"]]
  end

  def assert_too_large_refused(cfg_path)
    too_large, runs_before = large_project(body_bytes: 45_000, char: "z"), Dir.children(runs_dir).sort
    review = Giraffe::Control.read(cfg_path, input: StringIO.new(JSON.generate({"action" => "review", "project" => too_large})))
    assert_equal [true, 20], [review["project_graph"]["snapshot_too_large"], review["project_graph"]["issues"].size]
    assert_raises(Giraffe::Control::Refusal) { Giraffe::Control.read(cfg_path, input: StringIO.new(JSON.generate(start_input(too_large, review: review)))) }
    assert_equal runs_before, Dir.children(runs_dir).sort
  end
end
