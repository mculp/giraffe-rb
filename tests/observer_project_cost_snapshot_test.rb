# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "securerandom"
require_relative "../lib/giraffe/observer"
require_relative "../lib/giraffe/completion"
require_relative "../lib/giraffe/run_summary"
require_relative "../lib/giraffe/graph_view"
require_relative "../lib/giraffe/workflows/library"
require_relative "support/observer_run_fixture"

# Verifies settled/reserved cost fields emitted by Observer, Completion, and RunSummary.
class ObserverCostSplitSnapshotTest < Minitest::Test
  include ObserverRunFixture

  def test_observer_emits_settled_and_reserved_alongside_conservative_charged_usd
    run = start_with_calls("f" => call(state: "finished", charge: 0.025), "x" => call(state: "failed", charge: 0.5), "s" => call(state: "started", charge: 3.0),
                           "o" => {"role" => "review", "state" => "started", "output" => {"ok" => true}})
    observed = read(run.id).fetch("run")
    assert_equal [3.525, 0.525, 3.0], observed.values_at("charged_usd", "settled_usd", "reserved_usd")
  end

  def test_observer_reports_zero_floats_when_no_calls_exist
    observed = read(start.id).fetch("run")
    assert_equal [0.0, 0.0], observed.values_at("settled_usd", "reserved_usd")
  end

  def test_completion_and_run_summary_emit_settled_and_reserved_usd
    run = start_with_calls("f" => call(state: "finished", charge: 0.025), "s" => call(state: "started", charge: 3.0))
    completion = Giraffe::Completion.new(run).record
    stats = Giraffe::RunSummary.for(run).fetch("stats")
    assert_equal [3.025, 0.025, 3.0], completion.values_at("cost_usd", "settled_usd", "reserved_usd")
    assert_equal [0.025, 0.025, 3.0], stats.values_at("charged_usd", "settled_usd", "reserved_usd")
  end

  private

  def start_with_calls(calls)
    start.tap { |run| run.update(runtime: {"calls" => calls}) }
  end

  def call(state:, charge:) = {"role" => "build", "state" => state, "charge" => charge}
end

# Verifies project_mode and child_launch_errors on Observer and GraphView snapshots.
class ObserverProjectMetadataSnapshotTest < Minitest::Test
  include ObserverRunFixture

  def test_renamed_stack_and_prototype_presets_emit_project_mode
    stack = start_project("team-stack", parent: "giraffe-project-stack")
    proto = start_project("team-proto", parent: "giraffe-project-prototype")
    assert_mode(stack, expected: "stack")
    assert_mode(proto, expected: "prototype")
  end

  def test_legacy_preset_id_without_project_mode_key_still_resolves_mode
    legacy = Struct.new(:state, :workflow).new({"kind" => "project"}, {"id" => "giraffe-project-stack"})
    assert_equal "stack", Giraffe::GraphRollup::ProjectFields.project_mode(legacy)
    assert_equal "prototype", Giraffe::GraphRollup::ProjectFields.resolved_mode({"id" => "giraffe-project-prototype"})
  end

  def test_milestone_and_plain_issue_runs_omit_top_level_project_mode
    issue = start
    ms = Giraffe::Run.start(config, ticket: {"id" => "MS-1", "title" => "M1"}, kind: "milestone", parent_run_id: start_project("team-stack", parent: "giraffe-project-stack").id)
    assert_nil read(ms.id).dig("run", "project_mode")
    assert_nil read(issue.id).dig("run", "project_mode")
    refute read(issue.id).dig("run", "workflow").to_h.key?("project_mode")
  end

  def test_single_ticket_run_with_stack_preset_omits_project_mode_everywhere
    snap = Giraffe::Workflows::Library.new(config).resolve("giraffe-project-stack")
    ticket = Giraffe::Run.start(config.pinned(snap), ticket: {"id" => "ENG-1", "title" => "One ticket"})
    [read(ticket.id).fetch("run"), Giraffe::GraphView.new(ticket.reload!).snapshot].each do |view|
      refute view.key?("project_mode") || view["workflow"].to_h.key?("project_mode")
    end
  end

  def test_child_launch_errors_surface_and_omit_blank_entries
    run = start_project("team-stack", parent: "giraffe-project-stack")
    run.update(child_launch_errors: {"ISS-1" => "launch timed out", "ISS-2" => "   ", "ISS-3" => nil})
    assert_equal({"ISS-1" => "launch timed out"}, read(run.id).dig("run", "child_launch_errors"))
  end

  def test_child_launch_errors_mask_secret_tokens
    token = "ghp_#{"a1B2c3D4e5F6g7H8i9J0k1L2m3N4o5P6q7R8"}"
    errors = Giraffe::GraphRollup::ProjectFields.launch_errors(Struct.new(:state).new({"child_launch_errors" => {"ISS-1" => "bad #{token}", "ISS-2" => ""}}))
    assert_equal ["ISS-1"], errors.keys
    assert_includes errors["ISS-1"], "[REDACTED]"
    refute_includes errors["ISS-1"], token
  end

  def test_empty_child_launch_errors_omits_key
    run = start_project("team-stack", parent: "giraffe-project-stack")
    refute read(run.id).fetch("run").key?("child_launch_errors")
  end

  private

  def assert_mode(run, expected:)
    observed = read(run.id).fetch("run")
    assert_equal expected, observed["project_mode"]
    assert_equal expected, observed.dig("workflow", "project_mode")
    assert_equal expected, Giraffe::GraphView.new(run.reload!).snapshot["project_mode"]
  end

  def renamed_workflow(id, parent:)
    form = {"id" => id, "name" => "Renamed", "scope" => "project", "parent" => parent, "version" => 0, "finish" => "DONE", "nodes" => [], "settings" => {}}
    Giraffe::Workflows::Library.new(config).validate(form)
  end

  def start_project(id, parent:)
    Giraffe::Run.start(config.pinned(renamed_workflow(id, parent: parent)), ticket: {"id" => "PRJ-1", "title" => "Project"}, kind: "project")
  end
end

# Verifies per-child pr_base, pr_url, and retargeted_base on Observer and GraphView roll-ups.
class ObserverChildPrSnapshotTest < Minitest::Test
  include ObserverRunFixture

  def test_stack_children_emit_pr_base_pr_url_and_retargeted_base
    project, first, second = build_stack
    pubs = {first.id => {"repository" => "example/app", "number" => 11, "github_com" => true},
            second.id => {"repository" => "example/app", "number" => 12, "github_com" => false}}
    project.update(runtime: {"stack_retargets" => {"ISS-2" => {"pr" => 12, "from" => "giraffe/#{first.id}", "to" => "main"}}})
    assert_stack_children(project, pubs: pubs)
  end

  def test_explicit_nil_publication_and_malformed_pr_omit_pr_url
    project, first, = build_stack
    row = Giraffe::GraphRollup::ProjectFields.child_fields(project, node: "ISS-1", child: first, snapshot: {"publication" => nil})
    assert_equal({"pr_base" => "main"}, row)
    bad = {"repository" => "javascript:alert(1)", "number" => 1, "github_com" => true}
    assert_nil Giraffe::GraphRollup::ProjectFields.pr_url_for(bad)
  end

  def test_milestone_children_omit_pr_fields
    project = Giraffe::Run.start(config, ticket: {"id" => "PRJ", "title" => "P"}, kind: "project")
    ms = Giraffe::Run.start(config, ticket: {"id" => "MS-1", "title" => "M"}, kind: "milestone", parent_run_id: project.id)
    project.update(children: {"MS-1" => child_record(ms.id)})
    row = read(project.id).dig("run", "children").first
    %w[pr_base pr_url retargeted_base].each { |key| refute row.key?(key), key }
  end

  private

  def build_stack
    project = Giraffe::Run.start(config, ticket: {"id" => "PRJ", "title" => "Stack"}, kind: "project")
    first = start_child(project, id: "ISS-1", pr_base: "main")
    second = start_child(project, id: "ISS-2", pr_base: "giraffe/#{first.id}")
    project.update(children: {"ISS-1" => child_record(first.id), "ISS-2" => child_record(second.id)})
    [project, first, second]
  end

  def start_child(project, id:, pr_base:)
    cfg = Giraffe::Config.new(config.data.merge("pr_base" => pr_base), resolved: true)
    Giraffe::Run.start(cfg, ticket: {"id" => id, "title" => id}, kind: "issue", parent_run_id: project.id)
  end

  def child_record(id) = {"child_run_id" => id, "request_id" => "launch-#{id[0, 8]}", "outcome" => nil}

  def assert_stack_children(project, pubs:)
    rows = rollup_rows(project, pubs: pubs)
    assert_equal ["main", "https://github.com/example/app/pull/11", nil], rows.fetch("ISS-1").values_at("pr_base", "pr_url", "retargeted_base")
    assert_equal ["main", nil, "main"], rows.fetch("ISS-2").values_at("pr_base", "pr_url", "retargeted_base")
  end

  def rollup_rows(project, pubs:)
    child_snap = ->(child) { Giraffe::GraphView.new(child).snapshot(rollup: false).merge("publication" => pubs[child.id]) }
    rows = Giraffe::GraphView.new(project.reload!, child_snapshot: child_snap).snapshot.fetch("children")
    rows.to_h { |row| [row["node"], row] }
  end
end
