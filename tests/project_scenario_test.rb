# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "../lib/giraffe/control"
require_relative "../lib/giraffe/project/preview"
require_relative "../lib/giraffe/project/scheduler"
require_relative "../lib/giraffe/project/child_launcher"

# End-to-end scenario over a stubbed Linear project, driven by scheduler ticks against fake child runs.
#
#   M1: A, B, C        M2: D, E, F
#   D is blocked by A (merged, cross-milestone). E is blocked by B (merged). B's child run parks.
#   Caps: 2 active milestones, 2 active issues.
#
# The project run, milestone runs and issue runs are real journals. Child progress (running, parked, complete)
# is simulated by @world, which stands in for processes that outlive a controller restart.
class ProjectScenarioTest < Minitest::Test
  Launcher = Giraffe::Project::ChildLauncher
  Scheduler = Giraffe::Project::Scheduler

  LIMITS = {"max_active_milestones" => 2, "max_active_issues" => 2}.freeze

  LINEAR_PROJECT = {
    "project" => "Platform",
    "milestones" => [
      {"id" => "MS-1", "issue_ids" => %w[GIR-1 GIR-2 GIR-3]},
      {"id" => "MS-2", "issue_ids" => %w[GIR-4 GIR-5 GIR-6]}
    ],
    "issues" => %w[GIR-1 GIR-2 GIR-3 GIR-4 GIR-5 GIR-6].map { |id| {"id" => id} },
    "blockers" => [
      {"blocker" => "GIR-1", "blocked" => "GIR-4"}, # cross-milestone, default merged
      {"blocker" => "GIR-2", "blocked" => "GIR-5"}  # blocker will park
    ]
  }.freeze

  def setup
    @dir = Dir.mktmpdir("giraffe scenario ")
    base = Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => @dir, "runs_dir" => File.join(@dir, "runs"), "github_repo" => "example/app",
      "checks" => [["true"]], "spec_command" => ["ruby", "{spec}"]
    )
    @config = Giraffe::Config.new(base)
    @project_path = Giraffe::Run.start(@config, ticket: {"id" => "PROJ-1", "title" => "Platform"}, deferred: true, kind: "project").path
    @preview = Giraffe::Project::Preview.build(LINEAR_PROJECT)
    @spawned = []
    @world = Hash.new("running") # run_id => running | parked | complete
    @samples = []
  end

  def teardown = FileUtils.remove_entry(@dir)

  def spawner = ->(child, _revision, initial:) { @spawned << child.id if initial }
  def load_run(path) = Giraffe::Run.load(path)
  def run_path(id) = File.join(@dir, "runs", id, "run.jsonl")
  def project = load_run(@project_path)
  def milestone_run(id) = load_run(run_path(project.state["children"].fetch(id)["child_run_id"]))

  # Everything the scheduler reads, rebuilt from journals plus the externally held child states.
  def records
    milestones = {}
    issues = {}
    project.state["children"].each do |id, rec|
      milestones[id] = {"run_id" => rec["child_run_id"], "state" => @world[rec["child_run_id"]]}
      load_run(run_path(rec["child_run_id"])).state["children"].each do |issue, child|
        issues[issue] = {"run_id" => child["child_run_id"], "state" => @world[child["child_run_id"]],
                         "outcomes" => Array(child["outcome"])}
      end
    end
    {"milestones" => milestones, "issues" => issues}
  end

  def decide = Scheduler.decide(preview: @preview, records: records, limits: LIMITS)

  # One scheduler tick: ask for decisions and launch them through the recorded-intent launcher.
  def tick
    result = decide
    result["decisions"].each do |d|
      if d["action"] == "start_milestone"
        out = Launcher.new(project, launcher: spawner).launch(node: d["milestone"], ticket: {"id" => d["milestone"], "title" => "m"})
        @world[out["child_run_id"]] = "running"
      else
        parent = milestone_run(d["milestone"])
        out = Launcher.new(parent, launcher: spawner).launch(node: d["issue"], ticket: {"id" => d["issue"], "title" => "i"})
        @world[out["child_run_id"]] = "running"
      end
    end
    sample
    result
  end

  def sample
    r = records
    running_issues = r["issues"].values.count { |i| i["state"] == "running" }
    running_milestones = r["milestones"].values.count { |m| m["state"] == "running" }
    @samples << [running_milestones, running_issues]
  end

  def issue_record(id) = records["issues"].fetch(id)

  def finish(issue, *outcomes, state: "complete")
    parent = milestone_run(records["issues"].key?(issue) ? milestone_of(issue) : raise("unknown #{issue}"))
    l = Launcher.new(parent, launcher: spawner)
    outcomes.each { |o| l.record_outcome(node: issue, outcome: o) }
    @world[issue_record(issue)["run_id"]] = state
  end

  def milestone_of(issue) = LINEAR_PROJECT["milestones"].find { |m| m["issue_ids"].include?(issue) }["id"]
  def started(result) = result["decisions"].select { |d| d["action"] == "start_issue" }.map { |d| d["issue"] }.sort

  # Hierarchy as stored: ids, parent links, kinds, and recorded outcomes for every run under the project.
  def hierarchy
    project_state = project.state
    {
      "project" => [project.id, project_state["kind"]],
      "milestones" => project_state["children"].to_h do |node, rec|
        run = load_run(run_path(rec["child_run_id"]))
        [node, {
          "run_id" => rec["child_run_id"], "parent" => run.state["parent_run_id"], "kind" => run.state["kind"],
          "launch" => project_state["child_launches"][node],
          "issues" => run.state["children"].to_h do |issue, child|
            child_run = load_run(run_path(child["child_run_id"]))
            [issue, child.merge("parent" => child_run.state["parent_run_id"], "kind" => child_run.state["kind"],
                                "launch" => run.state.fetch("child_launches", {})[issue], "revision" => child_run.state["revision"])]
          end
        }]
      end
    }
  end

  def test_two_milestones_with_cross_dependency_and_parked_child_survive_restart
    assert @preview["schedulable"]

    # Tick 1: issue cap of 2 admits only the first two ready issues; everything else names why it waits.
    first = tick
    assert_equal %w[GIR-1 GIR-2], started(first)
    assert_match(/GIR-1 is not started \(requires merged\)/, first["waiting_on"]["GIR-4"].first)
    assert_match(/GIR-2 is not started/, first["waiting_on"]["GIR-5"].first)
    assert_match(/max_active_issues/, first["waiting_on"]["GIR-3"].first)
    assert_match(/max_active_issues/, first["waiting_on"]["GIR-6"].first)

    # GIR-1 publishes a draft but is not merged; GIR-2 parks.
    finish("GIR-1", "verified", "draft_pr", state: "running")
    finish("GIR-2", "parked", state: "parked")

    # Tick 2: the parked child frees a slot for an independent issue. The merged-dependent still waits on the draft.
    second = tick
    assert_equal %w[GIR-3], started(second)
    assert_match(/GIR-1 is running \(requires merged\)/, second["waiting_on"]["GIR-4"].first)
    assert_match(/GIR-2 is parked/, second["waiting_on"]["GIR-5"].first)

    # Tick 3: the second milestone starts for the independent GIR-6 while GIR-4 keeps waiting on the draft.
    finish("GIR-3", "merged")
    third_a = tick
    assert_equal %w[GIR-6], started(third_a)
    assert_equal %w[start_milestone start_issue], third_a["decisions"].map { |d| d["action"] }
    assert_match(/GIR-1 is running \(requires merged\)/, third_a["waiting_on"]["GIR-4"].first)
    finish("GIR-6", "merged")
    # Still nothing for GIR-4: a published draft does not imply a merge.
    assert_empty started(decide)
    assert_includes decide["waiting_on"].keys, "GIR-4"

    finish("GIR-1", "merged")
    third = tick
    assert_equal %w[GIR-4], started(third)
    finish("GIR-4", "merged")

    # Only the dependent of the parked item remains waiting; it is never started, parked is never complete.
    final = tick
    assert_empty final["decisions"]
    assert_equal ["GIR-5"], final["waiting_on"].keys
    assert_match(/GIR-2 is parked/, final["waiting_on"]["GIR-5"].first)
    assert_equal "parked", issue_record("GIR-2")["state"]
    refute_includes issue_record("GIR-2")["outcomes"], "merged"

    # Caps were never exceeded at any sample.
    assert @samples.all? { |m, i| m <= LIMITS["max_active_milestones"] && i <= LIMITS["max_active_issues"] }, @samples.inspect
    assert_equal %w[GIR-1 GIR-2 GIR-3 GIR-4 GIR-6], issues_launched

    # Simulated restart: drop every in-memory object and reload from the journals.
    before = hierarchy
    spawned_before = @spawned.dup
    run_dirs_before = Dir.children(File.join(@dir, "runs")).sort
    @spawned.clear

    assert_equal before, hierarchy
    after_tick = tick
    assert_empty after_tick["decisions"]
    assert_equal ["GIR-5"], after_tick["waiting_on"].keys
    3.times { records; hierarchy } # expanding or reconnecting is read-only
    assert_empty @spawned, "restart must not spawn or restart any child"
    assert_equal run_dirs_before, Dir.children(File.join(@dir, "runs")).sort
    assert_equal before, hierarchy
    assert_equal 1 + 2 + 5, run_dirs_before.size # project, two milestones, five issues
    assert_equal 7, spawned_before.size
    assert_equal spawned_before.uniq, spawned_before
  end

  def test_restart_mid_run_does_not_duplicate_running_children
    assert_equal %w[GIR-1 GIR-2], started(tick)
    snapshot = hierarchy
    @spawned.clear
    again = tick # a restarted controller sees the recorded running children
    assert_empty started(again)
    assert_empty @spawned
    assert_equal snapshot, hierarchy
    assert_equal [[1, 2]], @samples.last(1)
  end

  def issues_launched
    project.state["children"].keys.flat_map { |m| milestone_run(m).state["children"].keys }.sort
  end
end
