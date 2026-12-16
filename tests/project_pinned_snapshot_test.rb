# frozen_string_literal: true

require "minitest/autorun"
require "rbconfig"
require "tmpdir"
require "fileutils"
require_relative "../lib/giraffe/graph_view"

module ProjectPinnedFixtures
  Pinned = Giraffe::Project::PinnedSnapshot

  def setup
    @tmp = Dir.mktmpdir("giraffe-pin-test-")
    @repo = File.join(tmp, "app")
    Dir.mkdir(repo)
    @project = Giraffe::Run.start(config, ticket: {"id" => "PRJ", "title" => "Project"}, kind: "project")
  end

  def teardown = FileUtils.remove_entry(tmp)

  private

  attr_reader :tmp, :repo, :project

  def config
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => repo, "runs_dir" => File.join(tmp, "runs"), "github_repo" => "example/app",
      "checks" => [[RbConfig.ruby, "-e", "exit 0"]], "spec_command" => [RbConfig.ruby, "{spec}"], "runner" => "scripted"))
  end

  def graph(blockers: [{"blocker" => "A", "blocked" => "B"}], m1: %w[A B], m2: %w[C], issues: %w[A B C])
    {"project" => "P", "milestones" => [{"id" => "M1", "issue_ids" => m1}, {"id" => "M2", "issue_ids" => m2}],
     "issues" => issues.map { |id| {"id" => id} }, "blockers" => blockers}
  end

  def view(current = nil)
    Giraffe::GraphView.new(project, child_snapshot: ->(_) { {"nodes" => [], "questions" => []} }, current_project: current).snapshot
  end
end

# Pinning, canonical fingerprinting, refusal on re-pin, and tamper detection.
class ProjectPinnedSnapshotTest < Minitest::Test
  include ProjectPinnedFixtures

  def test_pin_writes_a_fingerprinted_snapshot_once
    record = Pinned.pin(project, graph: graph)
    assert_match(/\A\h{64}\z/, record["fingerprint"])
    reloaded = Giraffe::Run.load(project.path)
    assert_equal record, reloaded.state["project_snapshot"]
    assert reloaded.state["project_snapshot"]["graph"]["issues"].any?
  end

  def test_fingerprint_ignores_ordering
    a = Pinned.fingerprint(Pinned.canonical(graph(m1: %w[A B])))
    b = Pinned.fingerprint(Pinned.canonical(graph(m1: %w[B A], issues: %w[C B A])))
    assert_equal a, b
    refute_equal a, Pinned.fingerprint(Pinned.canonical(graph(blockers: [])))
  end

  def test_second_pin_is_refused_and_leaves_the_first
    first = Pinned.pin(project, graph: graph)
    error = assert_raises(Giraffe::Error) { Pinned.pin(project, graph: graph(blockers: [])) }
    assert_match(/already pinned/, error.message)
    assert_equal first, Pinned.read(project).slice("graph", "fingerprint")
  end

  def test_only_a_project_run_pins
    issue = Giraffe::Run.start(config, ticket: {"id" => "ISS-1", "title" => "Issue"}, kind: "issue")
    assert_raises(Giraffe::Error) { Pinned.pin(issue, graph: graph) }
  end

  def test_read_detects_a_tampered_pin
    Pinned.pin(project, graph: graph)
    assert Pinned.read(project)["intact"]
    project.update("project_snapshot" => project.state["project_snapshot"].merge("graph" => Pinned.canonical(graph(blockers: []))))
    refute Pinned.read(project)["intact"]
  end

  def test_read_is_nil_when_unpinned
    assert_nil Pinned.read(project)
  end
end

# Read-only drift reporting and GraphView exposure of pinned project snapshots.
class ProjectPinnedDriftTest < Minitest::Test
  include ProjectPinnedFixtures

  def test_no_drift_for_identical_graphs
    drift = Pinned.drift(graph, current: graph)
    refute drift["drifted"]
    assert_empty drift["summary"]
  end

  def test_drift_reports_new_blockers_removed_issues_and_moved_milestones
    current = graph(blockers: [{"blocker" => "A", "blocked" => "B"}, {"blocker" => "C", "blocked" => "A", "required" => "approved"}],
                    m1: %w[A], m2: %w[B], issues: %w[A B D])
    drift = Pinned.drift(graph, current: current)
    assert_drift_details(drift)
    assert_equal ["issue removed: C", "new blocker: C blocks A"], drift["summary"].select { |line| ["issue removed: C", "new blocker: C blocks A"].include?(line) }.sort
  end

  def test_snapshot_shows_pin_and_drift_without_mutating_the_run
    Pinned.pin(project, graph: graph)
    before = File.read(project.path)
    assert_plain_pin_view
    assert_equal ["blocker removed: A no longer blocks B"], view(graph(blockers: []))["drift"]["summary"]
    assert_equal [before, []], [File.read(project.path), Giraffe::Run.load(project.path).state.fetch("children", {}).keys]
  end

  def test_unpinned_project_has_no_pin_or_drift
    snapshot = view(graph)
    refute snapshot.key?("pinned_snapshot")
    refute snapshot.key?("drift")
  end

  private

  def assert_drift_details(drift)
    assert_equal [true, true], drift.values_at("drifted", "informational")
    assert_equal [{"blocker" => "C", "blocked" => "A", "required" => "approved"}], drift["new_blockers"]
    assert_equal [%w[C], %w[D]], drift.values_at("removed_issues", "added_issues")
    assert_equal [{"issue" => "B", "from" => "M1", "to" => "M2"}], drift["moved_milestones"]
  end

  def assert_plain_pin_view
    plain = view
    assert_equal true, plain["pinned_snapshot"]["intact"]
    refute plain.key?("drift")
  end
end
