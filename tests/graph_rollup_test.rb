# frozen_string_literal: true

require "minitest/autorun"
require "rbconfig"
require "tmpdir"
require "fileutils"
require "securerandom"
require_relative "../lib/giraffe/graph_view"

# The project/milestone roll-up: children with their progress and outcome, waiting-on reasons for unstarted
# children, and needs_attention derived on read. Runs are real; each child's own snapshot is canned so the test
# can say exactly what is waiting.
class GraphRollupTest < Minitest::Test
  def setup
    @tmp = Dir.mktmpdir("giraffe-rollup-test-")
    @repo = File.join(tmp, "app")
    Dir.mkdir(repo)
    build_hierarchy
  end

  def teardown = FileUtils.remove_entry(tmp)

  def test_milestone_counts_the_issue_needing_approval_with_a_path_to_its_gate
    attention = snapshot["needs_attention"]
    assert_equal [1, ["1 issue needs approval"]], attention.values_at("count", "summary")
    item = attention["items"].first
    assert_equal ["approval", "ISS-1", "waiting for approval of candidate #{'a' * 12}"], item.values_at("kind", "ticket", "reason")
    assert_equal({"run_ids" => [project.id, milestone_id, issue_id], "node_id" => "w-human-approval-before-publish"}, item["target"])
  end

  def test_children_show_actual_progress_and_recorded_outcome
    row = snapshot["children"].first
    assert_equal ["MS-1", milestone_id, "milestone", ["verified"]], row.values_at("node", "child_run_id", "kind", "outcome")
    assert_equal 1, row["needs_attention"]
  end

  def test_unstarted_child_reports_why_it_waits
    view = snapshot_for(milestone)
    waiting = view["children"].find { |row| row["node"] == "ISS-2" }
    assert_equal ["not_started", nil], waiting.values_at("run_state", "progress")
    refute_nil waiting["waiting_on"]
    assert_equal({"completed" => 1, "total" => 3}, view["children"].find { |row| row["node"] == "ISS-1" }["progress"])
  end

  def test_repeated_snapshots_write_nothing_and_create_no_runs
    first = snapshot
    before = tree
    3.times { assert_equal first, snapshot }
    assert_equal before, tree
  end

  def test_a_plain_issue_run_has_no_rollup_keys
    refute_includes Giraffe::GraphView.new(Giraffe::Run.start(config, ticket: {"id" => "X-1", "title" => "x"})).snapshot.keys, "needs_attention"
  end

  private

  attr_reader :tmp, :repo, :issue_id, :late_id, :milestone_id, :project, :milestone, :issue

  def build_hierarchy
    @issue_id, @late_id, @milestone_id = 3.times.map { SecureRandom.uuid }
    @project = Giraffe::Run.start(config, ticket: {"id" => "PRJ", "title" => "Project"}, kind: "project")
    @milestone = Giraffe::Run.start(config, ticket: {"id" => "MS-1", "title" => "Milestone"}, id: milestone_id, kind: "milestone", parent_run_id: project.id)
    @issue = Giraffe::Run.start(config, ticket: {"id" => "ISS-1", "title" => "Issue"}, id: issue_id, kind: "issue", parent_run_id: milestone_id)
    link_children
  end

  def link_children
    milestone.update(children: {"ISS-1" => child(issue_id), "ISS-2" => child(late_id)})
    project.update(children: {"MS-1" => child(milestone_id, outcome: ["verified"])})
  end

  def config
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => repo, "runs_dir" => File.join(tmp, "runs"), "github_repo" => "example/app",
      "checks" => [[RbConfig.ruby, "-e", "exit 0"]], "spec_command" => [RbConfig.ruby, "{spec}"], "runner" => "scripted"))
  end

  def child(id, outcome: nil) = {"child_run_id" => id, "request_id" => "launch-#{id[0, 8]}", "outcome" => outcome}
  def node(id, run_state:, status:, kind: nil) = {"id" => id, "run_state" => run_state, "status" => status, "blocked_reasons" => [], "kind" => kind}.compact
  def snapshot = snapshot_for(project)
  def snapshot_for(run) = Giraffe::GraphView.new(run, child_snapshot: ->(child_run) { canned.fetch(child_run.id) }).snapshot

  def canned
    gate = node("w-human-approval-before-publish", run_state: "pending", status: "waiting_for_answers", kind: "approval")
    nodes = [node("BUILD", run_state: "completed", status: "completed"), gate, node("PUBLISH", run_state: "pending", status: "blocked"), node("DONE", run_state: "out_of_scope", status: "blocked")]
    {issue_id => {"nodes" => nodes, "questions" => [{"id" => "q1", "kind" => "approval", "text" => "approve?"}], "candidate_sha" => "a" * 40, "terminal" => false},
     milestone_id => {"nodes" => [], "questions" => [], "terminal" => false}}
  end

  def tree = Dir.glob(File.join(tmp, "runs", "**", "*")).sort.to_h { |path| [path, File.file?(path) ? File.binread(path) : nil] }
end
