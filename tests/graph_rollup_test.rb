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
    @repo = File.join(@tmp, "app")
    Dir.mkdir(@repo)
    @issue_id, @late_id, @milestone_id = 3.times.map { SecureRandom.uuid }
    @project = Giraffe::Run.start(config, ticket: {"id" => "PRJ", "title" => "Project"}, kind: "project")
    @milestone = Giraffe::Run.start(config, ticket: {"id" => "MS-1", "title" => "Milestone"}, id: @milestone_id, kind: "milestone", parent_run_id: @project.id)
    @issue = Giraffe::Run.start(config, ticket: {"id" => "ISS-1", "title" => "Issue"}, id: @issue_id, kind: "issue", parent_run_id: @milestone_id)
    @milestone.update(children: {"ISS-1" => child(@issue_id, nil), "ISS-2" => child(@late_id, nil)})
    @project.update(children: {"MS-1" => child(@milestone_id, ["verified"])})
  end

  def teardown = FileUtils.remove_entry(@tmp)

  def config
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => @repo, "runs_dir" => File.join(@tmp, "runs"), "github_repo" => "example/app",
      "checks" => [[RbConfig.ruby, "-e", "exit 0"]], "spec_command" => [RbConfig.ruby, "{spec}"], "runner" => "scripted"))
  end

  def child(id, outcome) = {"child_run_id" => id, "request_id" => "launch-#{id[0, 8]}", "outcome" => outcome}

  def node(id, run_state, status, **more) = {"id" => id, "run_state" => run_state, "status" => status, "blocked_reasons" => []}.merge(more.transform_keys(&:to_s))

  def canned
    gate = node("w-human-approval-before-publish", "pending", "waiting_for_answers", kind: "approval")
    {@issue_id => {"nodes" => [node("BUILD", "completed", "completed"), gate, node("PUBLISH", "pending", "blocked"), node("DONE", "out_of_scope", "blocked")],
                   "questions" => [{"id" => "q1", "kind" => "approval", "text" => "approve?"}], "candidate_sha" => "a" * 40, "terminal" => false},
     @milestone_id => {"nodes" => [], "questions" => [], "terminal" => false}}
  end

  def snapshot
    snapshots = canned
    Giraffe::GraphView.new(@project, child_snapshot: ->(run) { snapshots.fetch(run.id) }).snapshot
  end

  def test_milestone_counts_the_issue_needing_approval_with_a_path_to_its_gate
    attention = snapshot["needs_attention"]
    assert_equal 1, attention["count"]
    assert_equal ["1 issue needs approval"], attention["summary"]
    item = attention["items"].first
    assert_equal "approval", item["kind"]
    assert_equal "ISS-1", item["ticket"]
    assert_equal "waiting for approval of candidate #{'a' * 12}", item["reason"]
    assert_equal({"run_ids" => [@project.id, @milestone_id, @issue_id], "node_id" => "w-human-approval-before-publish"}, item["target"])
  end

  def test_children_show_actual_progress_and_recorded_outcome
    row = snapshot["children"].first
    assert_equal ["MS-1", @milestone_id, "milestone", ["verified"]], row.values_at("node", "child_run_id", "kind", "outcome")
    assert_equal 1, row["needs_attention"]
  end

  def test_unstarted_child_reports_why_it_waits
    snapshots = canned
    view = Giraffe::GraphView.new(@milestone, child_snapshot: ->(run) { snapshots.fetch(run.id) }).snapshot
    waiting = view["children"].find { |row| row["node"] == "ISS-2" }
    assert_equal "not_started", waiting["run_state"]
    assert_nil waiting["progress"]
    refute_nil waiting["waiting_on"]
    started = view["children"].find { |row| row["node"] == "ISS-1" }
    assert_equal({"completed" => 1, "total" => 3}, started["progress"])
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

  def tree = Dir.glob(File.join(@tmp, "runs", "**", "*")).sort.to_h { |path| [path, File.file?(path) ? File.binread(path) : nil] }
end
