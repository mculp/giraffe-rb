# frozen_string_literal: true

require "minitest/autorun"
require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../lib/giraffe/control"
require_relative "../lib/giraffe/observer"
require_relative "../lib/giraffe/project/driver"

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
        {"id" => "ISS-1", "title" => "Build graph core", "milestone_id" => "MS-1"},
        {"id" => "ISS-2", "title" => "Add approval badge", "milestone_id" => "MS-1"},
        {"id" => "ISS-3", "title" => "Wire cross-milestone deploy", "milestone_id" => "MS-2"},
        {"id" => "ISS-4", "title" => "Ship telemetry", "milestone_id" => "MS-2"}
      ],
      "blockers" => blockers
    }
  end

  def test_review_start_pin_tick_and_observe_end_to_end
    review = Giraffe::Control::ProjectReview.new(@config, {"action" => "review", "project" => sample_project}, launcher: spawner).call
    assert review["project_graph"]["schedulable"]
    assert_equal "Platform Rollout", review["ticket"]["title"]

    started = Giraffe::Control::ProjectReview.new(
      @config,
      {"action" => "start", "project" => sample_project, "request_id" => review["request_id"], "fingerprint" => review["fingerprint"]},
      launcher: spawner
    ).call
    assert_equal "accepted", started["status"]
    project_id = started["run_id"]

    # Retry with the same request_id is idempotent and launches nothing twice.
    before_spawn = @spawned.dup
    retry_reply = Giraffe::Control::ProjectReview.new(
      @config,
      {"action" => "start", "project" => sample_project, "request_id" => review["request_id"], "fingerprint" => review["fingerprint"]},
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

    # ISS-1 reaches draft_pr (NOT merged) and ISS-2 pauses/parks; tick starts independent ISS-4 in MS-2 while ISS-3 still waits!
    ms1_run = Giraffe::Run.load(File.join(@runs_dir, ms1["child_run_id"], "run.jsonl"))
    iss1 = Giraffe::Run.load(File.join(@runs_dir, ms1_run.state["children"]["ISS-1"]["child_run_id"], "run.jsonl"))
    iss2 = Giraffe::Run.load(File.join(@runs_dir, ms1_run.state["children"]["ISS-2"]["child_run_id"], "run.jsonl"))
    iss1.update(status: "draft_pr")
    iss2.update(status: "paused", error: "fix limit reached")

    project_run = Giraffe::Run.load(File.join(@runs_dir, project_id, "run.jsonl"))
    tick2 = Giraffe::Project::Driver.new(project_run, launcher: spawner).tick
    assert_equal %w[start_milestone start_issue], tick2["decisions"].map { |d| d["action"] }
    assert_equal "ISS-4", tick2["decisions"].last["issue"]
    assert_match(/requires merged/, tick2["waiting_on"]["ISS-3"].first)

    # Confirming merge via PR adapter (or recorded outcome) unlocks ISS-3 on next tick.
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
    review = Giraffe::Control::ProjectReview.new(@config, {"action" => "review", "project" => bad}, launcher: spawner).call
    refute review["project_graph"]["schedulable"]
    refute_empty review["project_graph"]["cycles"]
    refute_empty review["project_graph"]["missing_links"]

    error = assert_raises(Giraffe::Control::Refusal) do
      Giraffe::Control::ProjectReview.new(
        @config,
        {"action" => "start", "project" => bad, "request_id" => review["request_id"], "fingerprint" => review["fingerprint"]},
        launcher: spawner
      ).call
    end
    assert_equal "project_unschedulable", error.message
    assert_empty @spawned
  end

  def test_cli_project_preview_reads_project_file
    file = File.join(@dir, "project.json")
    File.write(file, JSON.generate(sample_project))
    bin = File.expand_path("../bin/giraffe", __dir__)
    out, err, status = Open3.capture3(RbConfig.ruby, bin, "project_preview", "--project-file", file)
    assert status.success?, err
    parsed = JSON.parse(out)
    assert parsed["schedulable"]
    assert_equal 2, parsed["milestones"].size
    assert_equal 4, parsed["issues"].size
  end
end
