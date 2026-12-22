# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "open3"
require "json"
require "fileutils"
require_relative "../lib/giraffe/config"
require_relative "../lib/giraffe/run"
require_relative "../lib/giraffe/runs"
require_relative "support/observer_run_fixture"
require_relative "support/workflow_library_helpers"

module RunsCliHelper
  include ObserverRunFixture

  BIN = File.expand_path("../bin/giraffe", __dir__)

  def giraffe(*args, chdir: dir)
    Open3.capture3(RbConfig.ruby, BIN, "runs", *args, chdir: chdir)
  end

  def json(*args) = JSON.parse(giraffe(*args, "--json").first)
  def listed(*args) = json("--runs-dir", root, *args).fetch("runs")
  def table(*args) = giraffe("--runs-dir", root, *args).first
end

class RunsCliSelectionTest < Minitest::Test
  include RunsCliHelper

  def test_config_runs_dir_is_used_and_runs_dir_flag_overrides_it
    run = start_in(custom)
    start
    body = json("--config", config_file)
    assert_equal [custom, [run.id]], [body["runs_dir"], body["runs"].map { |r| r["run_id"] }]
    assert_equal root, json("--config", config_file, "--runs-dir", root)["runs_dir"]
  end

  def test_default_and_explicit_limit
    22.times { start }
    assert_equal 20, json("--runs-dir", root)["runs"].size
    assert_equal 3, json("--runs-dir", root, "--limit", "3")["runs"].size
  end

  def test_restored_run_is_marked_in_both_outputs
    File.write(Giraffe::LocalStore.sibling(start.path, ".inspected.json"), JSON.generate("read_only" => true))
    start
    assert_equal({true => 1, false => 1}, json("--runs-dir", root)["runs"].map { |r| r["restored"] }.tally)
    assert_match(/\(restored\)/, giraffe("--runs-dir", root).first)
  end

  def test_unreadable_run_does_not_hide_others
    File.write(File.join(start.directory, "run.state.jsonl"), "not JSON")
    good = start
    body = json("--runs-dir", root)
    assert_equal [1, [good.id]], [body["skipped"], body["runs"].map { |r| r["run_id"] }]
  end

  def test_adopted_pr_ticket_without_publication_shows_no_pr
    Giraffe::Run.start(config, ticket: {"id" => "A-1", "title" => "adopt", "adopt_pr" => 42})
    assert_nil json("--runs-dir", root)["runs"].first["pr"]
    assert_match(/\s-\s+\d+s\s*$/, giraffe("--runs-dir", root).first.lines.last)
  end

  private

  def custom = File.join(dir, "custom-store")

  def start_in(path)
    settings = config.data.merge("runs_dir" => path)
    Giraffe::Run.start(Giraffe::Config.new(settings), ticket: {"id" => "C-1", "title" => "t"})
  end

  def config_file
    File.join(dir, "g.json").tap { |path| File.write(path, JSON.generate("repo" => dir, "runs_dir" => custom, "checks" => [["true"]])) }
  end
end

class RunsCliTest < Minitest::Test
  include RunsCliHelper

  def test_lists_runs_newest_first_in_json_shape
    ids = Array.new(3) { start.id }
    body = json("--runs-dir", root)
    assert_equal [root, true], [body["runs_dir"], body["ok"]]
    assert_equal newest_first(ids), body["runs"].map { |r| r["run_id"] }
    refute body.key?("skipped")
  end

  def test_json_row_fields
    start
    row = json("--runs-dir", root)["runs"].first
    assert_equal %w[charged_usd created_at pr reserved_usd restored run_id settled_usd status step ticket updated_at], row.keys.sort
    assert_equal({"id" => "DEMO-1", "title" => "A greeting"}, row["ticket"])
    assert_nil row["pr"]
  end

  def test_limit_applies_and_skipped_stays_catalog_wide
    3.times { start }
    File.write(File.join(start.directory, "run.state.jsonl"), "not JSON")
    body = json("--runs-dir", root, "--limit", "1")
    assert_equal [1, 1], [body["runs"].size, body["skipped"]]
    assert_includes giraffe("--runs-dir", root).first, "1 unreadable"
  end

  def test_human_table_has_short_id_title_and_dash_for_missing_pr
    run = start
    out = giraffe("--runs-dir", root).first
    assert_includes out, run.id[0, 8]
    assert_includes out, "DEMO-1: A greeting"
    assert_match(/\s-\s+\d+s\s*$/, out.lines.last)
  end

  def test_default_dir_is_pwd_giraffe_runs_and_missing_dir_is_empty_and_not_created
    assert_equal [], json["runs"]
    assert_equal "No runs found in #{File.realpath(dir)}/.giraffe/runs.\n", giraffe.first
    refute File.exist?(File.join(dir, ".giraffe"))
  end

  def test_listing_writes_nothing
    start
    before = files
    giraffe("--runs-dir", root)
    giraffe("--runs-dir", root, "--json")
    assert_equal before, files
  end

  def test_invalid_flags_fail_with_a_single_line_error
    start
    [%w[--limit 0], %w[--limit -2], %w[--limit abc], %w[--bogus]].each do |args|
      assert_clean_failure(giraffe(*args, "--runs-dir", root))
    end
  end

  def test_missing_config_fails_instead_of_falling_back_to_default_dir
    FileUtils.mkdir_p(File.join(dir, ".giraffe"))
    FileUtils.cp_r(root, File.join(dir, ".giraffe", "runs")) if File.exist?(root)
    assert_clean_failure(giraffe("--config", File.join(dir, "nope.json")))
  end

  def test_limit_on_another_command_is_rejected
    _out, err, status = Open3.capture3(RbConfig.ruby, BIN, "doctor", "--limit", "3", chdir: dir)
    refute status.success?
    assert_includes err, "--limit requires runs"
  end

  private

  def newest_first(ids)
    created = Giraffe::Observer.new(root).read["runs"].to_h { |r| [r["run_id"], r["created_at"]] }
    ids.sort_by { |id| [created[id], id] }.reverse
  end

  def assert_clean_failure(result)
    _out, err, status = result
    refute status.success?
    refute_match(/\.rb:\d+/, err)
    assert_equal 1, err.lines.size
  end
end

class RunsCliCostTest < Minitest::Test
  include RunsCliHelper

  def test_no_calls_and_no_extra_badges
    start
    assert_equal [0.0, 0.0, 0.0], amounts
    output = table
    assert_equal %w[RUN TICKET STATUS STEP COST PR UPDATED], output.lines.first.split
    assert_match(/\$0\.00\s+-\s+\d+s\s*\z/, output)
  end

  def test_settled_spend_excludes_the_held_reservation
    record("paid" => charge("finished", cost: 1), "failed" => charge("failed", cost: 0.25), "timeout" => charge("started", cost: 0.35))
    assert_equal [1.60, 1.25, 0.35], amounts
    assert_includes table, "$1.25 (+$0.35 held)"
  end

  def test_settled_only_and_subcent_charges
    record("paid" => charge("finished", cost: 0.000024))
    assert_equal [0.000024, 0.000024, 0.0], amounts
    assert_match(/\$0\.000024\s+-\s+\d+s\s*\z/, table)
  end

  def test_journal_before_workflow_pinning_still_reports_held_cost
    run = start
    legacy = run.state.merge("config" => config.data, "runtime" => {"calls" => {"pending" => charge("started", cost: 2)}})
    File.write(File.join(run.directory, "run.state.jsonl"), "#{JSON.generate(legacy)}\n")
    assert_equal [2.0, 0.0, 2.0], amounts
    assert_includes table, "$0.00 (+$2.00 held)"
  end

  def test_incomplete_detail_keeps_the_catalog_row_and_unknown_amounts
    run = start
    incomplete_journal(run)
    assert_equal [nil, nil, nil], amounts
    assert_equal [run.id, "-", "invalid"], listed.first.values_at("run_id", "step", "updated_at")
    assert_match(/running\s+-\s+-\s+-\s+-\s*\z/, table)
  end

  private

  def amounts = listed.first.fetch_values("charged_usd", "settled_usd", "reserved_usd")
  def charge(state, cost:) = {"role" => "build", "state" => state, "charge" => cost}
  def record(calls) = start.update(runtime: {"calls" => calls})

  def incomplete_journal(run)
    row = run.state.slice("version", "revision", "run_id", "ticket", "status").merge("created_at" => "invalid")
    File.write(File.join(run.directory, "run.state.jsonl"), "#{JSON.generate(row)}\n")
  end
end

class RunsCliProjectTest < Minitest::Test
  include RunsCliHelper

  def test_prototype_and_its_child_have_distinct_badges
    project = parent("prototype")
    child = launch(project, node: "project", status: "delivered")
    rows = listed.to_h { |run| [run["run_id"], run] }
    assert_project(rows.fetch(project.id), expected: ["project", "prototype", 1, 1, 0])
    assert_child(rows.fetch(child.id), parent: project)
  end

  def test_stack_counts_children_outside_the_page
    project = parent("stack")
    %w[A B].each { |id| launch(project, node: id, status: "delivered").update(created_at: "2020-01-01T00:00:00Z") }
    assert_project(listed("--limit", "1").first, expected: ["project", "stack", 2, 2, 0])
    assert_includes table("--limit", "1"), "project:stack 2/2 delivered"
  end

  def test_stack_counts_delivered_children_and_pending_issues
    project = stack
    launch(project, node: "A", status: "delivered")
    launch(project, node: "B", status: "draft_pr")
    assert_project(listed.last, expected: ["project", "stack", 3, 1, 0])
    assert_includes table, "project:stack 1/3 delivered"
  end

  def test_launch_error_count_omits_blanks_and_never_copies_the_message
    project = stack
    project.update(child_launch_errors: {"B" => "launch detail", "C" => " "})
    assert_project(listed.first, expected: ["project", "stack", 3, 0, 1])
    assert_includes table, "project:stack 0/3 delivered (1 launch error)"
    refute_includes JSON.generate(listed), "launch detail"
  end

  def test_child_badge_is_independent_of_the_limit
    project = parent("stack")
    launch(project, node: "A", status: "running")
    assert_equal project.id, listed("--limit", "1").first["parent_run_id"]
    assert_includes table("--limit", "1"), "parent:#{project.id[0, 8]}"
  end

  private

  def parent(mode)
    preset = Giraffe::Workflows::Library.new(config).resolve("giraffe-project-#{mode}")
    Giraffe::Run.start(config.pinned(preset), ticket: {"id" => "P1", "title" => "Checkout"}, kind: "project")
  end

  def stack
    issues = %w[A B C].map { |id| {"id" => id, "title" => id} }
    parent("stack").tap { |run| Giraffe::Project::PinnedSnapshot.pin(run, graph: {"issues" => issues}) }
  end

  def launch(project, node:, status:)
    child = Giraffe::Run.start(project.config, ticket: {"id" => node, "title" => "Part"}, kind: "issue", parent_run_id: project.id)
    child.update(status: status)
    project.update(children: project.state["children"].merge(node => {"child_run_id" => child.id}))
    child
  end

  def assert_project(row, expected:)
    assert_equal expected, row.fetch_values("kind", "project_mode", "child_count", "delivered_count", "child_launch_error_count")
    refute row.key?("parent_run_id")
    refute row.key?("children")
  end

  def assert_child(row, parent:)
    assert_equal ["issue", parent.id], row.fetch_values("kind", "parent_run_id")
    refute row.key?("project_mode")
    refute row.key?("child_count")
    assert_includes table, "parent:#{parent.id[0, 8]}"
    assert_includes table, "project:prototype 1/1 delivered"
  end
end

class RunsCliSelectorTest < Minitest::Test
  include WorkflowLibraryFixtures
  include RunsCliHelper

  def test_narrowed_selection_is_a_count_without_paths_or_reasons
    record("tests" => paths(13), "fallback" => false, "reason" => "selected 13 tests")
    assert_equal({"test_count" => 13, "fallback" => false}, listed.first.fetch("selector"))
    assert_includes table, "sel:13"
  end

  def test_offloaded_selection_keeps_the_total_beyond_the_preview
    run = record("tests" => paths(400))
    result = read(run.id).dig("run", "nodes").find { |node| node["selector"] }["selector"]
    assert_operator result["tests"].size, :<, 400
    assert_equal({"test_count" => 400}, listed.first.fetch("selector"))
    assert_includes table, "sel:400"
  end

  def test_fallback_shows_only_the_reason_code
    record("tests" => [], "fallback" => true, "reason" => "audit_invalid: audit missing")
    assert_equal({"test_count" => 0, "fallback" => true, "reason_code" => "audit_invalid"}, listed.first.fetch("selector"))
    output = table
    assert_includes output, "sel:fallback(audit_invalid)"
    refute_includes output, "audit missing"
  end

  def test_fallback_with_free_text_has_no_badge_detail
    record("tests" => [], "fallback" => true, "reason" => "no safe set\nmore text")
    assert_equal({"test_count" => 0, "fallback" => true}, listed.first.fetch("selector"))
    assert_match(/sel:fallback\s*\z/, table)
  end

  def test_a_missing_blob_does_not_leak_stale_counts
    run = record("tests" => paths(400))
    FileUtils.remove_entry(File.join(run.directory, "tool_outputs"))
    refute listed.first.key?("selector")
    refute_includes table, "sel:"
  end

  private

  def paths(count)
    Array.new(count) { |i| {"path" => "test/case_#{i}_test.rb", "reason" => "changed"} }
  end

  def selector_config
    definition = tool(role: "selector", inputs: [], outputs: %w[tests fallback reason])
    settings = Giraffe::Config.new(config.data.merge("workflow_tools" => {"Selector" => definition}), resolved: true)
    form_data = form(nodes: [tool_node("w-select", label: "Selector")])
    settings.pinned(Giraffe::Workflows::Library.new(settings).validate(form_data))
  end

  def record(outputs)
    run = Giraffe::Run.start(selector_config, ticket: {"id" => "T1", "title" => "Pick tests"})
    id = SecureRandom.uuid
    stored = Giraffe::Workflows::ToolStore.store(run.directory, attempt_id: id, outputs: outputs)
    run.checkpoint_entry("workflow_progress", key: "w-select", value: stored.merge(attempt(run, id: id)))
    run
  end

  def attempt(run, id:)
    graph = run.coordinator.recorded_view(verify_blobs: false).fetch("state")
    progress = Giraffe::Workflows::Progress.new(state: run.state, graph: graph)
    {"attempt_id" => id, "iteration" => 1, "status" => "completed", "subject" => progress.subject(run.workflow["nodes"].first)}
  end
end

class RunsRowTest < Minitest::Test
  def test_failed_detail_read_falls_back_to_catalog_row
    row = {"run_id" => "r1", "ticket" => {"id" => "T", "title" => "x"}, "status" => "running", "created_at" => "2026-01-01T00:00:00Z"}
    observer = Object.new
    def observer.read(_id) = raise(Giraffe::Error, "boom")
    result = Giraffe::Runs::Row.build(row, observer: observer)
    assert_equal ["-", "2026-01-01T00:00:00Z", nil], [result.step, result.updated_at, result.pr]
  end

  def test_publication_links_step_updated_and_restored
    gh = build("nodes" => nodes, "events" => [{"ts" => "2026-01-01T00:05:00Z"}], "publication" => publication(true))
    assert_equal ["BUILD", "https://github.com/a/b/pull/7", "2026-01-01T00:05:00Z", true], [gh.step, gh.pr, gh.updated_at, gh.restored]
  end

  def test_non_github_publication_and_last_completed_step
    other = build("nodes" => nodes.take(1), "publication" => publication(false))
    assert_equal ["PLAN", "a/b#7"], [other.step, other.pr]
  end

  def test_first_active_step_and_last_current_selector_are_independent
    first = {"id" => "A", "status" => "active", "selector" => {"tests" => [{}]}}
    last = {"id" => "B", "status" => "failed", "selector" => {"tests" => [], "fallback" => true, "reason" => "selection_unavailable"}}
    result = build("nodes" => [first, last])
    assert_equal "A", result.step
    assert_equal({test_count: 0, fallback: true, reason_code: "selection_unavailable"}, result.selector)
  end

  def test_elapsed_formatting
    f = Giraffe::Runs::Table.method(:elapsed)
    assert_equal %w[0s 59s 1m 59m 1h 23h 1d 3d 0s], [-5, 59.9, 60, 3599, 3600, 86_399, 86_400, 3 * 86_400, 0].map { |s| f.call(s) }
  end

  private

  def nodes = [{"id" => "PLAN", "status" => "completed"}, {"id" => "BUILD", "status" => "running"}]
  def publication(github) = {"repository" => "a/b", "number" => 7, "github_com" => github}

  def build(snapshot)
    row = {"run_id" => "r1", "ticket" => {"id" => "T", "title" => "x"}, "status" => "running", "created_at" => "2026-01-01T00:00:00Z", "restored" => true}
    observer = Object.new
    observer.define_singleton_method(:read) { |_id| {"run" => snapshot} }
    Giraffe::Runs::Row.build(row, observer: observer)
  end
end
