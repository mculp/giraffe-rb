# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "tmpdir"
require_relative "../lib/giraffe/observer"
require_relative "../lib/giraffe/runs"
require_relative "../lib/giraffe/workflows/library"
require_relative "support/observer_run_fixture"
require_relative "support/catalog_row_helpers"

# The catalog row contract. A field that does not apply, or cannot be read, is absent and never null.
class ObserverCatalogContractTest < Minitest::Test
  include ObserverRunFixture
  include CatalogRowHelpers

  LEAN = %w[created_at revision run_id status ticket].freeze
  COSTS = %w[charged_usd reserved_usd settled_usd].freeze
  PROJECT = %w[child_launch_errors_count children_delivered children_total kind project_mode].freeze

  def test_a_plain_run_adds_only_its_costs
    run = start
    row = row_of(run)
    assert_equal (LEAN + COSTS).sort, row.keys.sort
    assert_equal run.state.slice("run_id", "created_at", "status", "revision"), row.slice("run_id", "created_at", "status", "revision")
    assert_equal({"id" => "DEMO-1", "title" => "A greeting"}, row["ticket"])
  end

  def test_a_project_adds_its_mode_and_counts_and_a_child_names_its_parent
    stack = project("stack")
    child = launch(stack, node: "A", status: "running")
    assert_equal (LEAN + COSTS + PROJECT).sort, row_of(stack).keys.sort
    assert_equal (LEAN + COSTS + %w[kind parent_run_id]).sort, row_of(child).keys.sort
    assert_equal ["issue", stack.id], row_of(child).values_at("kind", "parent_run_id")
  end

  def test_a_selected_run_has_the_same_row_as_an_unselected_one
    stack = project("stack")
    launch(stack, node: "A", status: "delivered")
    stack.update(runtime: {"calls" => {"c" => call("started", charge: 2.0)}}, child_launch_errors: {"B" => "timed out"})
    assert_equal read["runs"], read(stack.id)["runs"]
  end

  def test_reading_the_catalog_writes_nothing
    launch(project("prototype"), node: "project", status: "running")
    before = files
    read
    assert_equal before, files
  end
end

class ObserverCatalogProjectTest < Minitest::Test
  include ObserverRunFixture
  include CatalogRowHelpers

  FIELDS = %w[project_mode children_total children_delivered child_launch_errors_count].freeze

  def test_a_stack_counts_launched_pending_and_delivered_children
    stack = project("stack", issues: %w[A B C])
    launch(stack, node: "A", status: "delivered")
    launch(stack, node: "B", status: "draft_pr")
    assert_equal ["stack", 3, 1, 0], row_of(stack).values_at(*FIELDS)
  end

  def test_a_prototype_counts_its_single_child
    prototype = project("prototype", issues: %w[A B])
    assert_equal ["prototype", 0, 0, 0], row_of(prototype).values_at(*FIELDS)
    launch(prototype, node: "project", status: "delivered")
    assert_equal ["prototype", 1, 1, 0], row_of(prototype).values_at(*FIELDS)
  end

  def test_launch_errors_are_counted_without_blanks_or_their_text
    stack = project("stack", issues: %w[A B C])
    rewrite(stack, "child_launch_errors" => {"A" => "token ghp_#{'a' * 36}", "B" => "  ", "C" => nil})
    assert_equal 1, row_of(stack)["child_launch_errors_count"]
    refute_match(/ghp_|REDACTED|token/, JSON.generate(read))
  end

  def test_a_preset_pinned_before_modes_were_recorded_resolves_by_its_id
    stack = project("stack")
    workflow = stack.workflow.except("project_mode")
    rewrite(stack, "config" => stack.state["config"].merge("workflow_snapshot" => workflow))
    assert_equal "stack", row_of(stack)["project_mode"]
  end

  def test_a_project_without_a_preset_has_counts_and_no_mode
    plain = Giraffe::Run.start(config, ticket: {"id" => "P1", "title" => "Plain"}, kind: "project")
    assert_equal [nil, 0, 0, 0], row_of(plain).values_at(*FIELDS)
    refute row_of(plain).key?("project_mode")
  end

  def test_only_a_project_run_has_project_fields
    ticket = Giraffe::Run.start(preset("stack"), ticket: {"id" => "T1", "title" => "One ticket"})
    milestone = Giraffe::Run.start(config, ticket: {"id" => "M1", "title" => "M"}, kind: "milestone", parent_run_id: project("stack").id)
    [ticket, milestone].each { |run| assert_empty row_of(run).slice(*FIELDS) }
  end

  def test_a_child_that_two_directories_claim_is_not_counted_as_delivered
    stack = project("stack")
    child = launch(stack, node: "A", status: "delivered")
    FileUtils.cp_r(child.directory, File.join(root, "copy"))
    assert_equal ["stack", 1, 0, 0], row_of(stack).values_at(*FIELDS)
    assert_equal 0, cli_row(stack)[:delivered_count]
  end
end

class ObserverCatalogCostTest < Minitest::Test
  include ObserverRunFixture
  include CatalogRowHelpers

  FIELDS = %w[charged_usd settled_usd reserved_usd].freeze

  def test_a_settled_reservation_moves_on_the_next_read_of_the_same_observer
    observer = Giraffe::Observer.new(root)
    before, after = around_settling { observer.read["runs"].first }
    assert_equal [2.0, 0.0, 2.0], before.values_at(*FIELDS)
    assert_equal [0.75, 0.75, 0.0], after.values_at(*FIELDS)
    assert_equal before["revision"] + 1, after["revision"]
  end

  def test_a_selected_row_reports_costs_from_the_revision_it_names
    observer = Giraffe::Observer.new(root).scanned
    before, after = around_settling { observer.read(observer.read["runs"].first["run_id"]) }
    [before, after].each { |result| assert_equal result["run"].slice("revision", *FIELDS), result["runs"].first.slice("revision", *FIELDS) }
    assert_equal [0.0, 0.75], [before, after].map { |result| result["runs"].first["settled_usd"] }
  end

  def test_an_amount_that_is_not_a_cost_is_left_out
    run = start
    rewrite(run, "runtime" => {"calls" => {"c" => call("finished", charge: -1)}})
    assert_equal({"reserved_usd" => 0.0}, row_of(run).slice(*FIELDS))
  end

  def test_an_amount_too_large_for_json_does_not_break_the_response
    run = start
    text = JSON.generate(run.state.merge("runtime" => {"calls" => {"c" => call("finished", charge: 1)}}))
    write_state(run, text: text.sub('"charge":1', '"charge":1e999'))
    assert_equal({"reserved_usd" => 0.0}, row_of(run).slice(*FIELDS))
    assert JSON.generate(read)
  end

  private

  # What the block reads while a call holds $2.00, and again once the call has settled at $0.75.
  def around_settling
    ledger = Giraffe::CallLedger.new(start)
    held = ledger.reserve("build:1", request: Struct.new(:role, :attempt).new("build", "attempt-1"), limit: 2.0)
    before = yield
    ledger.finished(held, usage: {"cost_usd" => 0.75})
    [before, yield]
  end
end

class ObserverCatalogDamageTest < Minitest::Test
  include ObserverRunFixture
  include CatalogRowHelpers

  WRONG_TYPES = [
    {"runtime" => "x"}, {"config" => []}, {"config" => {"workflow_snapshot" => "x"}}, {"children" => nil}, {"project_snapshot" => {"graph" => 7}},
    {"child_launch_errors" => [1]}, {"parent_run_id" => {"a" => 1}}, {"runtime" => {"workflow_progress" => 3}}
  ].freeze

  def test_missing_ledger_keeps_the_row_and_leaves_out_its_costs
    run = start
    write_state(run, text: JSON.generate(run.state.except("runtime", "config")))
    assert_equal %w[created_at revision run_id status ticket], row_of(run).keys.sort
    assert_equal 0, read["skipped"]
  end

  def test_one_damaged_part_leaves_the_others_readable
    stack = project("stack")
    rewrite(stack, "children" => {"A" => "not a record"}, "runtime" => {"calls" => []})
    row = row_of(stack)
    assert_equal ["stack", 0], row.values_at("project_mode", "child_launch_errors_count")
    assert_empty row.slice("children_total", "children_delivered", "charged_usd", "settled_usd", "reserved_usd")
  end

  def test_wrong_types_never_raise_or_hide_another_run
    good = start
    WRONG_TYPES.each { |change| rewrite(project("stack"), **change) }
    result = read
    assert_equal [WRONG_TYPES.size + 1, 0], [result["runs"].size, result["skipped"]]
    assert_equal 0.0, row_of(good)["settled_usd"]
  end

  def test_an_invalid_parent_is_left_out
    run = start
    rewrite(run, "kind" => "issue", "parent_run_id" => "../elsewhere")
    refute row_of(run).key?("parent_run_id")
  end

  def test_empty_partial_and_corrupt_directories_are_passed_over
    good = start
    damaged = ["", "{", "[]", "null"].each { |text| write_state(start, text: text) }
    leave_partial_directories
    result = read
    assert_equal [[good.id], damaged.size], [result["runs"].map { |row| row["run_id"] }, result["skipped"]]
  end

  private

  def leave_partial_directories
    Dir.mkdir(File.join(root, "empty"))
    FileUtils.rm(File.join(start.directory, "run.jsonl"))
  end
end

# The CLI listing takes its numbers from full snapshots. The catalog must agree with it, and with the selected run.
class ObserverCatalogParityTest < Minitest::Test
  include ObserverRunFixture
  include CatalogRowHelpers

  CLI = {"kind" => :kind, "parent_run_id" => :parent_run_id, "project_mode" => :project_mode, "children_total" => :child_count,
         "children_delivered" => :delivered_count, "child_launch_errors_count" => :child_launch_error_count,
         "charged_usd" => :charged_usd, "settled_usd" => :settled_usd, "reserved_usd" => :reserved_usd}.freeze
  SNAPSHOT = %w[kind parent_run_id project_mode charged_usd settled_usd reserved_usd].freeze

  def test_every_shared_field_matches_the_cli_row_and_the_snapshot
    family.each do |run|
      row = row_of(run)
      assert_equal cli_row(run).slice(*CLI.values), CLI.filter_map { |name, cli| [cli, row[name]] if row.key?(name) }.to_h
      assert_equal read(run.id)["run"].slice(*SNAPSHOT), row.slice(*SNAPSHOT)
    end
  end

  def test_listing_many_runs_scans_the_directory_once
    3.times { start }
    listing = Giraffe::Runs.new({runs_dir: root}).call
    assert_equal read["runs"].map { |row| row["run_id"] }, listing.rows.map(&:run_id)
    assert(listing.rows.all? { |row| row.settled_usd == 0.0 })
  end

  private

  def family
    stack = project("stack", issues: %w[A B C D])
    children = {"A" => "delivered", "B" => "running", "C" => "draft_pr"}.map { |node, status| launch(stack, node: node, status: status) }
    calls = {"a" => call("finished", charge: 1.25), "b" => call("started", charge: 0.35), "c" => call("failed", charge: 0.1)}
    stack.update(runtime: {"calls" => calls}, child_launch_errors: {"D" => "timed out", "C" => " "}, child_launches: {"D" => "failed"})
    [stack, *children, project("prototype"), start]
  end
end
