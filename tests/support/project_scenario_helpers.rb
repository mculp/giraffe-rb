# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require_relative "../../lib/giraffe/control"
require_relative "../../lib/giraffe/project/preview"
require_relative "../../lib/giraffe/project/scheduler"
require_relative "../../lib/giraffe/project/child_launcher"

# Drives a stubbed Linear project through real journals while tracking externally held child process states.
class ProjectScenarioWorld
  Launcher = Giraffe::Project::ChildLauncher
  Scheduler = Giraffe::Project::Scheduler
  LIMITS = {"max_active_milestones" => 2, "max_active_issues" => 2}.freeze

  LINEAR_PROJECT = {
    "project" => "Platform",
    "milestones" => [{"id" => "MS-1", "issue_ids" => %w[GIR-1 GIR-2 GIR-3]}, {"id" => "MS-2", "issue_ids" => %w[GIR-4 GIR-5 GIR-6]}],
    "issues" => %w[GIR-1 GIR-2 GIR-3 GIR-4 GIR-5 GIR-6].map { |id| {"id" => id} },
    "blockers" => [{"blocker" => "GIR-1", "blocked" => "GIR-4"}, {"blocker" => "GIR-2", "blocked" => "GIR-5"}]
  }.freeze

  attr_reader :dir, :preview, :spawned, :samples

  def initialize
    @dir = Dir.mktmpdir("giraffe scenario ")
    @project_path = Giraffe::Run.start(build_config, ticket: {"id" => "PROJ-1", "title" => "Platform"}, deferred: true, kind: "project").path
    @preview = Giraffe::Project::Preview.build(LINEAR_PROJECT)
    @spawned, @world, @samples = [], Hash.new("running"), []
  end

  def cleanup = FileUtils.remove_entry(dir)
  def decide = Scheduler.decide(preview: preview, records: records, limits: LIMITS)
  def issue_record(id) = records["issues"].fetch(id)
  def run_dirs = Dir.children(File.join(dir, "runs")).sort
  def issues_launched = project.state["children"].keys.flat_map { |m| milestone_run(m).state["children"].keys }.sort

  def records
    milestones, issues = {}, {}
    project.state["children"].each { |id, rec| collect_milestone(id, rec: rec, milestones: milestones, issues: issues) }
    {"milestones" => milestones, "issues" => issues}
  end

  def tick
    result = decide
    result["decisions"].each { |decision| apply_decision(decision) }
    sample
    result
  end

  def finish(issue, *outcomes, state: "complete")
    parent = milestone_run(records["issues"].key?(issue) ? milestone_of(issue) : raise("unknown #{issue}"))
    launcher = Launcher.new(parent, launcher: spawner)
    outcomes.each { |outcome| launcher.record_outcome(node: issue, outcome: outcome) }
    world[issue_record(issue)["run_id"]] = state
  end

  def hierarchy
    state = project.state
    {"project" => [project.id, state["kind"]], "milestones" => state["children"].to_h { |node, rec| [node, milestone_entry(node, rec: rec, parent_state: state)] }}
  end

  private

  attr_reader :project_path, :world

  def build_config
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => dir, "runs_dir" => File.join(dir, "runs"), "github_repo" => "example/app",
      "checks" => [["true"]], "spec_command" => ["ruby", "{spec}"]))
  end

  def spawner = ->(child, _revision, initial:) { spawned << child.id if initial }
  def load_run(path) = Giraffe::Run.load(path)
  def run_path(id) = File.join(dir, "runs", id, "run.jsonl")
  def project = load_run(project_path)
  def milestone_run(id) = load_run(run_path(project.state["children"].fetch(id)["child_run_id"]))
  def milestone_of(issue) = LINEAR_PROJECT["milestones"].find { |m| m["issue_ids"].include?(issue) }["id"]

  def collect_milestone(id, rec:, milestones:, issues:)
    milestones[id] = {"run_id" => rec["child_run_id"], "state" => world[rec["child_run_id"]]}
    load_run(run_path(rec["child_run_id"])).state["children"].each do |issue, child|
      issues[issue] = {"run_id" => child["child_run_id"], "state" => world[child["child_run_id"]], "outcomes" => Array(child["outcome"])}
    end
  end

  def apply_decision(decision)
    parent = decision["action"] == "start_milestone" ? project : milestone_run(decision["milestone"])
    node = decision["action"] == "start_milestone" ? decision["milestone"] : decision["issue"]
    title = decision["action"] == "start_milestone" ? "m" : "i"
    out = Launcher.new(parent, launcher: spawner).launch(node: node, ticket: {"id" => node, "title" => title})
    world[out["child_run_id"]] = "running"
  end

  def sample
    current = records
    samples << [current["milestones"].values.count { |m| m["state"] == "running" }, current["issues"].values.count { |i| i["state"] == "running" }]
  end

  def milestone_entry(node, rec:, parent_state:)
    run = load_run(run_path(rec["child_run_id"]))
    {"run_id" => rec["child_run_id"], "parent" => run.state["parent_run_id"], "kind" => run.state["kind"],
     "launch" => parent_state["child_launches"][node],
     "issues" => run.state["children"].to_h { |issue, child| [issue, issue_entry(issue, child: child, parent_run: run)] }}
  end

  def issue_entry(issue, child:, parent_run:)
    child_run = load_run(run_path(child["child_run_id"]))
    child.merge("parent" => child_run.state["parent_run_id"], "kind" => child_run.state["kind"],
                "launch" => parent_run.state.fetch("child_launches", {})[issue], "revision" => child_run.state["revision"])
  end
end
