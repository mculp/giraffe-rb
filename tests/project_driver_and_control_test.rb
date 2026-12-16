# frozen_string_literal: true

require "minitest/autorun"
require "fileutils"
require "json"
require "json_schemer"
require "open3"
require "rbconfig"
require "stringio"
require "tmpdir"
require_relative "../lib/giraffe/control"
require_relative "../lib/giraffe/observer"
require_relative "../lib/giraffe/project/driver"
require_relative "../lib/giraffe/shapes"
require_relative "../lib/giraffe/workflows/approval"
require_relative "../lib/giraffe/workflows/gate"

class ProjectDriverAndControlTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir("giraffe-project-control-")
    @repo = File.join(@dir, "app")
    FileUtils.mkdir_p(@repo)
    git("init", "-q", "-b", "main")
    git("-c", "user.name=Test", "-c", "user.email=test@example.test", "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "base")
    @runs_dir = File.join(@dir, "runs")
    @config = Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => @repo, "runs_dir" => @runs_dir, "base" => "main",
      "github_repo" => "example/app", "runner" => "scripted",
      "checks" => [[RbConfig.ruby, "-e", "exit 0"]], "spec_command" => [RbConfig.ruby, "{spec}"],
      "max_active_milestones" => 2, "max_active_issues" => 2
    ))
    @spawned = []
  end

  def teardown = FileUtils.remove_entry(@dir)

  def git(*args)
    out, err, status = Open3.capture3("git", "-C", @repo, *args)
    raise "git #{args.join(' ')} failed: #{err}" unless status.success?
    out
  end

  def spawner = ->(child, _rev, initial:) { @spawned << child.id if initial }

  def sample_project(blockers: [{"blocker" => "ISS-1", "blocked" => "ISS-3"}])
    {
      "project" => {"id" => "proj-1", "name" => "Platform Rollout", "url" => "https://linear.app/acme/project/platform-rollout"},
      "milestones" => [
        {"id" => "MS-1", "name" => "Foundation", "issue_ids" => %w[ISS-1 ISS-2]},
        {"id" => "MS-2", "name" => "Launch", "issue_ids" => %w[ISS-3 ISS-4]}
      ],
      "issues" => [
        {"id" => "ISS-1", "title" => "Build graph core", "description" => "Must preserve export format v2", "milestone_id" => "MS-1"},
        {"id" => "ISS-2", "title" => "Add approval badge", "description" => "Show badge on narrow panels", "milestone_id" => "MS-1"},
        {"id" => "ISS-3", "title" => "Wire cross-milestone deploy", "description" => "Wait for merge", "milestone_id" => "MS-2"},
        {"id" => "ISS-4", "title" => "Ship telemetry", "description" => "Independent metric emitter", "milestone_id" => "MS-2"}
      ],
      "blockers" => blockers
    }
  end

  def start_project(project_data = sample_project, config: @config)
    review = Giraffe::Control::ProjectReview.new(config, input: {"action" => "review", "project" => project_data}, launcher: spawner).call
    started = Giraffe::Control::ProjectReview.new(
      config,
      input: {"action" => "start", "project" => project_data, "request_id" => review["request_id"], "fingerprint" => review["fingerprint"]},
      launcher: spawner
    ).call
    [review, started]
  end

  def test_review_start_pin_tick_and_observe_end_to_end
    review, started = start_project
    assert review["project_graph"]["schedulable"]
    assert_equal "Platform Rollout", review["ticket"]["title"]
    # Public preview omits issue descriptions, while launched children keep their full requirements.
    assert review["project_graph"]["issues"].none? { |i| i.key?("description") }
    assert_equal "accepted", started["status"]
    project_id = started["run_id"]

    # Retry with the same request_id is idempotent and launches nothing twice.
    before_spawn = @spawned.dup
    retry_reply = Giraffe::Control::ProjectReview.new(
      @config,
      input: {"action" => "start", "project" => sample_project, "request_id" => review["request_id"], "fingerprint" => review["fingerprint"]},
      launcher: spawner
    ).call
    assert_equal project_id, retry_reply["run_id"]
    assert_equal before_spawn, @spawned

    # Observer exposes hierarchy, pinned snapshot, titles, and unstarted milestones/issues without launching anything.
    observed = Giraffe::Observer.new(@runs_dir).read(project_id)
    run_view = observed["run"]
    assert_equal "project", run_view["kind"]
    assert run_view["pinned_snapshot"]["intact"]
    ms1 = run_view["children"].find { |c| c["node"] == "MS-1" }
    ms2 = run_view["children"].find { |c| c["node"] == "MS-2" }
    assert_equal "Foundation", ms1["title"]
    assert_equal "Launch", ms2["title"]
    assert_equal "not_started", ms2["run_state"]
    assert_equal before_spawn, @spawned

    # Launched child issue run preserves its full Linear ticket description.
    ms1_run = Giraffe::Run.load(File.join(@runs_dir, ms1["child_run_id"], "run.jsonl"))
    iss1 = Giraffe::Run.load(File.join(@runs_dir, ms1_run.state["children"]["ISS-1"]["child_run_id"], "run.jsonl"))
    iss2 = Giraffe::Run.load(File.join(@runs_dir, ms1_run.state["children"]["ISS-2"]["child_run_id"], "run.jsonl"))
    assert_equal "Must preserve export format v2", iss1.state.dig("ticket", "description")
    iss1.update(status: "draft_pr")
    iss2.update(status: "paused", error: "fix limit reached")

    project_run = Giraffe::Run.load(File.join(@runs_dir, project_id, "run.jsonl"))
    tick2 = Giraffe::Project::Driver.new(project_run, launcher: spawner).tick
    assert_equal %w[start_milestone start_issue], tick2["decisions"].map { |d| d["action"] }
    assert_equal "ISS-4", tick2["decisions"].last["issue"]
    assert_match(/requires merged/, tick2["waiting_on"]["ISS-3"].first)

    # Confirming merge via recorded outcome unlocks ISS-3 on next tick.
    Giraffe::Project::ChildLauncher.new(ms1_run.reload!, launcher: spawner).record_outcome(node: "ISS-1", outcome: "merged")
    tick3 = Giraffe::Project::Driver.new(project_run.reload!, launcher: spawner).tick
    assert_equal ["ISS-3"], tick3["decisions"].map { |d| d["issue"] }

    # Observing milestone shows parked ISS-2 attention and direct target path without mutating anything.
    spawned_final = @spawned.dup
    ms1_view = Giraffe::Observer.new(@runs_dir).read(ms1["child_run_id"])["run"]
    assert_equal "milestone", ms1_view["kind"]
    assert_equal project_id, ms1_view["parent_run_id"]
    assert_equal 1, ms1_view["needs_attention"]["count"]
    assert_equal ["1 issue is parked"], ms1_view["needs_attention"]["summary"]
    assert_equal spawned_final, @spawned
  end

  def test_unschedulable_project_with_cycle_or_missing_link_is_refused_on_start
    bad = sample_project(blockers: [{"blocker" => "ISS-1", "blocked" => "ISS-2"}, {"blocker" => "ISS-2", "blocked" => "ISS-1"}, {"blocker" => "EXT-9", "blocked" => "ISS-3"}])
    review = Giraffe::Control::ProjectReview.new(@config, input: {"action" => "review", "project" => bad}, launcher: spawner).call
    refute review["project_graph"]["schedulable"]
    refute_empty review["project_graph"]["cycles"]
    refute_empty review["project_graph"]["missing_links"]

    error = assert_raises(Giraffe::Control::Refusal) do
      Giraffe::Control::ProjectReview.new(
        @config,
        input: {"action" => "start", "project" => bad, "request_id" => review["request_id"], "fingerprint" => review["fingerprint"]},
        launcher: spawner
      ).call
    end
    assert_equal "project_unschedulable", error.message
    assert_empty @spawned
  end

  def test_cli_project_preview_and_dry_run_refusal_on_project_start
    file = File.join(@dir, "project.json")
    File.write(file, JSON.generate(sample_project))
    bin = File.expand_path("../bin/giraffe", __dir__)
    out, err, status = Open3.capture3(RbConfig.ruby, bin, "project_preview", "--project-file", file)
    assert status.success?, err
    parsed = JSON.parse(out)
    assert parsed["schedulable"]
    assert_equal 2, parsed["milestones"].size

    cfg_file = File.join(@dir, "dry.json")
    File.write(cfg_file, JSON.generate(@config.data.merge("dry_run" => true)))
    _out, err, status = Open3.capture3(RbConfig.ruby, bin, "project_start", "--config", cfg_file, "--project-file", file)
    refute status.success?
    assert_match(/dry run/, err)
    refute File.exist?(@runs_dir)
  end

  def test_pre_upgrade_run_keeps_orca_controls_without_project_cap_keys
    legacy_run = Giraffe::Run.start(@config, ticket: {"id" => "OLD-1", "title" => "Pre-upgrade issue"}, deferred: true)
    legacy_cfg = legacy_run.state["config"].except("max_active_milestones", "max_active_issues", "per_milestone_cap")
    legacy_run.update(config: legacy_cfg, status: "paused")
    snapshot = Giraffe::GraphView.new(legacy_run).snapshot
    actions = Giraffe::Control::RunCommands.new(@config).available(legacy_run, snapshot: snapshot)
    assert_includes actions, "resume"
    assert_includes actions, "cancel"
  end

  def test_hierarchy_checkpoints_satisfy_enforcing_temper_harness_schema
    _review, started = start_project
    project = Giraffe::Run.load(File.join(@runs_dir, started["run_id"], "run.jsonl"))
    ms_id = project.state["children"]["MS-1"]["child_run_id"]
    milestone = Giraffe::Run.load(File.join(@runs_dir, ms_id, "run.jsonl"))
    iss_id = milestone.state["children"]["ISS-1"]["child_run_id"]
    issue = Giraffe::Run.load(File.join(@runs_dir, iss_id, "run.jsonl"))

    schema = PrGraph::Shapes.build.fetch(PrGraph::Shapes::HARNESS)
    schemer = JSONSchemer.schema(schema)
    [project, milestone, issue].each do |run|
      checkpoint = Giraffe::MirrorScrub.state(run.state).except("workflow_revision")
      errors = schemer.validate(checkpoint).to_a
      assert_empty errors, "expected #{run.state['kind']} checkpoint to pass Temper schema: #{errors.map { |e| e['error'] }}"
    end
  end

  def test_merged_pr_reader_unlocks_dependent_without_manual_record_outcome
    _review, started = start_project
    project = Giraffe::Run.load(File.join(@runs_dir, started["run_id"], "run.jsonl"))
    ms1 = Giraffe::Run.load(File.join(@runs_dir, project.state["children"]["MS-1"]["child_run_id"], "run.jsonl"))
    iss1 = Giraffe::Run.load(File.join(@runs_dir, ms1.state["children"]["ISS-1"]["child_run_id"], "run.jsonl"))
    iss2 = Giraffe::Run.load(File.join(@runs_dir, ms1.state["children"]["ISS-2"]["child_run_id"], "run.jsonl"))
    iss2.update(status: "paused", error: "waiting")
    iss1.update(status: "draft_pr")

    sha = "a" * 40
    write_real_publish_manifest(iss1, sha, pr: 42)
    adapter = ->(repo, num) { repo == "example/app" && num == 42 ? {"state" => "MERGED", "headRefOid" => sha} : {"state" => "OPEN"} }

    tick = Giraffe::Project::Driver.new(project.reload!, launcher: spawner, pr_adapter: adapter).tick
    launched_issues = tick["decisions"].select { |d| d["action"] == "start_issue" }.map { |d| d["issue"] }
    assert_includes launched_issues, "ISS-3"
    assert_includes ms1.reload!.state["children"]["ISS-1"]["outcome"], "merged"
  end

  def test_approved_gate_decision_unlocks_approved_dependency
    approval_cfg = Giraffe::Config.new(@config.data.merge(
      "workflow" => {"name" => "Gated", "nodes" => [{"id" => "w-approve-publish", "kind" => "approval", "name" => "Approve", "before" => "PUBLISH", "after" => [], "prompt" => "Approve?"}]}
    ))
    data = sample_project(blockers: [{"blocker" => "ISS-1", "blocked" => "ISS-3", "required" => "approved"}])
    _review, started = start_project(data, config: approval_cfg)
    project = Giraffe::Run.load(File.join(@runs_dir, started["run_id"], "run.jsonl"))
    ms1 = Giraffe::Run.load(File.join(@runs_dir, project.state["children"]["MS-1"]["child_run_id"], "run.jsonl"))
    iss1 = Giraffe::Run.load(File.join(@runs_dir, ms1.state["children"]["ISS-1"]["child_run_id"], "run.jsonl"))
    iss2 = Giraffe::Run.load(File.join(@runs_dir, ms1.state["children"]["ISS-2"]["child_run_id"], "run.jsonl"))
    iss2.update(status: "paused", error: "parked")

    # Record a real approval gate pause and accept it via Workflows::Approval.
    node = iss1.workflow["nodes"].find { |n| n["id"] == "w-approve-publish" }
    subject = Giraffe::Workflows::Progress.new(state: iss1.state, graph: iss1.coordinator.recorded_view(verify_blobs: false).fetch("state")).subject(node)
    qid = "workflow-w-approve-publish"
    iss1.update(
      status: "waiting_for_answers",
      questions: [{"id" => qid, "kind" => "approval", "role" => "Approve", "text" => "Approve?", "node_id" => "w-approve-publish"}],
      runtime: {"workflow_progress" => {"w-approve-publish" => {"subject" => subject, "approval_id" => qid, "status" => "waiting_for_answers", "attempt_id" => "att-1", "iteration" => 1}}}
    )
    Giraffe::Workflows::Approval.new(iss1, id: qid, actor: "tester").accept!

    tick = Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick
    launched_issues = tick["decisions"].select { |d| d["action"] == "start_issue" }.map { |d| d["issue"] }
    assert_includes launched_issues, "ISS-3"
    assert_includes ms1.reload!.state["children"]["ISS-1"]["outcome"], "approved"
  end

  def test_cancelled_project_refuses_tick_and_launches_nothing
    _review, started = start_project
    project = Giraffe::Run.load(File.join(@runs_dir, started["run_id"], "run.jsonl"))
    ms1 = Giraffe::Run.load(File.join(@runs_dir, project.state["children"]["MS-1"]["child_run_id"], "run.jsonl"))
    Giraffe::Run.load(File.join(@runs_dir, ms1.state["children"]["ISS-2"]["child_run_id"], "run.jsonl")).update(status: "delivered")

    project.cancel
    spawned_before = @spawned.dup
    assert_raises(Giraffe::Cancelled) { Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick }
    assert_raises(Giraffe::Control::Refusal) { Giraffe::Control.new(@config).call({"action" => "project_tick", "id" => project.id}) }
    assert_equal spawned_before, @spawned
  end

  def test_cancelled_milestone_skips_its_remaining_issues_and_starts_independent_work
    cap_one = Giraffe::Config.new(@config.data.merge("max_active_issues" => 1))
    data = {
      "project" => {"id" => "proj-cancel-ms", "name" => "Milestone Cancel"},
      "milestones" => [
        {"id" => "MS-1", "name" => "One", "issue_ids" => %w[GIR-1 GIR-2]},
        {"id" => "MS-2", "name" => "Two", "issue_ids" => %w[GIR-3]}
      ],
      "issues" => [
        {"id" => "GIR-1", "title" => "First", "milestone_id" => "MS-1"},
        {"id" => "GIR-2", "title" => "Second", "milestone_id" => "MS-1"},
        {"id" => "GIR-3", "title" => "Independent", "milestone_id" => "MS-2"}
      ],
      "blockers" => []
    }
    _review, started = start_project(data, config: cap_one)
    project = Giraffe::Run.load(File.join(@runs_dir, started["run_id"], "run.jsonl"))
    ms1 = Giraffe::Run.load(File.join(@runs_dir, project.state["children"]["MS-1"]["child_run_id"], "run.jsonl"))
    gir1 = Giraffe::Run.load(File.join(@runs_dir, ms1.state["children"]["GIR-1"]["child_run_id"], "run.jsonl"))

    # Cancel MS-1 while GIR-1 is running; once GIR-1 finishes, GIR-2 is skipped and independent GIR-3 launches.
    ms1.cancel
    gir1.update(status: "delivered")
    tick = Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick
    assert_equal %w[start_milestone start_issue], tick["decisions"].map { |d| d["action"] }
    assert_equal "GIR-3", tick["decisions"].last["issue"]
    assert_equal ["milestone MS-1 is cancelled"], tick["waiting_on"]["GIR-2"]
  end

  def test_large_project_over_512kib_review_and_non_project_payload_over_512kib_refused
    cfg_path = File.join(@dir, "giraffe.json")
    File.write(cfg_path, JSON.generate(@config.data))
    body_text = "x" * 28_000
    large = {
      "project" => {"id" => "proj-big", "name" => "Large Specs"},
      "milestones" => [{"id" => "MS-1", "name" => "All", "issue_ids" => (1..20).map { |n| "BIG-#{n}" }}],
      "issues" => (1..20).map { |n| {"id" => "BIG-#{n}", "title" => "Issue #{n}", "description" => body_text, "milestone_id" => "MS-1"} },
      "blockers" => []
    }
    json = JSON.generate({"action" => "review", "project" => large})
    assert_operator json.bytesize, :>, Giraffe::Control::MAX_BYTES

    reply = Giraffe::Control.read(cfg_path, input: StringIO.new(json))
    assert reply["project_graph"]["schedulable"]
    assert_equal 20, reply["project_graph"]["issues"].size
    assert reply["project_graph"]["issues"].none? { |i| i.key?("description") }

    # Starting a reviewed project near the persisted-size boundary succeeds and pins cleanly.
    started = Giraffe::Control::ProjectReview.new(
      @config,
      input: {"action" => "start", "project" => large, "request_id" => reply["request_id"], "fingerprint" => reply["fingerprint"]},
      launcher: spawner
    ).call
    assert_equal "accepted", started["status"]
    project = Giraffe::Run.load(File.join(@runs_dir, started["run_id"], "run.jsonl"))
    assert Giraffe::Project::PinnedSnapshot.read(project)["intact"]

    # A project exceeding MAX_GRAPH_BYTES still previews (showing milestones/blockers), and start refuses before creating any run.
    too_large = large.merge("issues" => (1..20).map { |n| {"id" => "BIG-#{n}", "title" => "Issue #{n}", "description" => "z" * 45_000, "milestone_id" => "MS-1"} })
    runs_before = Dir.children(@runs_dir).sort
    too_large_review = Giraffe::Control.read(cfg_path, input: StringIO.new(JSON.generate({"action" => "review", "project" => too_large})))
    assert_equal true, too_large_review["project_graph"]["snapshot_too_large"]
    assert_equal 20, too_large_review["project_graph"]["issues"].size
    assert_raises(Giraffe::Control::Refusal) do
      Giraffe::Control.read(cfg_path, input: StringIO.new(JSON.generate({
        "action" => "start", "project" => too_large,
        "request_id" => too_large_review["request_id"], "fingerprint" => too_large_review["fingerprint"]
      })))
    end
    assert_equal runs_before, Dir.children(@runs_dir).sort

    oversized_non_project = JSON.generate({"action" => "observe", "padding" => "y" * (Giraffe::Control::MAX_BYTES + 100)})
    assert_raises(Giraffe::Control::Refusal) { Giraffe::Control.read(cfg_path, input: StringIO.new(oversized_non_project)) }
  end

  private

  def write_real_publish_manifest(run, sha, pr:)
    artifact_path = run.path.sub(/\.jsonl\z/, ".artifacts.jsonl")
    build_att = SecureRandom.uuid
    run.store.event_log.emit(run.path, run_id: run.id, session: run.state["session"], payload: {"e" => "node", "node" => "BUILD", "phase" => "start", "attempt_id" => build_att, "iteration" => 1})
    run.store.artifact_log.store(artifact_path, execution_path: run.path, run_id: run.id, session: run.state["session"],
                                 metadata: {"family" => "build_manifest", "node" => "BUILD", "attempt_id" => build_att, "producer" => "giraffe-harness", "input_sha" => sha, "candidate_sha" => sha, "content_type" => "application/json", "wake_id" => nil, "perspective" => "author", "covered_outcomes" => []},
                                 content: JSON.generate({"candidate_sha" => sha}))
    run.store.event_log.emit(run.path, run_id: run.id, session: run.state["session"], payload: {"e" => "node", "node" => "BUILD", "phase" => "done", "attempt_id" => build_att, "iteration" => 1})
    pub_att = SecureRandom.uuid
    run.store.event_log.emit(run.path, run_id: run.id, session: run.state["session"], payload: {"e" => "node", "node" => "PUBLISH", "phase" => "start", "attempt_id" => pub_att, "iteration" => 1})
    manifest = {"schema_version" => 1, "action" => "created", "observed_at" => "2026-12-15T15:00:00Z",
                "repository" => {"id" => "R_1", "name_with_owner" => "example/app"},
                "pull_request" => {"id" => "PR_1", "number" => pr, "url" => "https://github.com/example/app/pull/#{pr}",
                                   "head_sha" => sha, "head_ref" => "codex/iss-1", "base_ref" => "main",
                                   "is_draft" => true, "state" => "open", "updated_at" => "2026-12-15T15:00:00Z"}}
    run.store.artifact_log.store(artifact_path, execution_path: run.path, run_id: run.id, session: run.state["session"],
                                 metadata: {"family" => "publish_manifest", "node" => "PUBLISH", "attempt_id" => pub_att, "producer" => "giraffe-harness", "input_sha" => sha, "candidate_sha" => sha, "content_type" => "application/json", "wake_id" => nil, "perspective" => "external_service", "covered_outcomes" => []},
                                 content: JSON.generate(manifest))
    run.store.event_log.emit(run.path, run_id: run.id, session: run.state["session"], payload: {"e" => "publish", "pr" => pr, "candidate_sha" => sha})
    run.store.event_log.emit(run.path, run_id: run.id, session: run.state["session"], payload: {"e" => "node", "node" => "PUBLISH", "phase" => "done", "attempt_id" => pub_att, "iteration" => 1})
  end
end
