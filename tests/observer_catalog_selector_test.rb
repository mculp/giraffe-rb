# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "tmpdir"
require_relative "support/workflow_library_helpers"
require_relative "support/observer_run_fixture"
require_relative "../lib/giraffe/observer"
require_relative "../lib/giraffe/runs"

# Real tool attempts in a real journal, with subjects computed as the engine computes them.
module CatalogSelectorHelpers
  include WorkflowLibraryFixtures
  include ObserverRunFixture

  private

  def rows = read["runs"]
  def summary = rows.first["selector_summary"]
  def cli_selector = Giraffe::Runs.new({runs_dir: root}).call.rows.first.to_h[:selector]

  def paths(count) = Array.new(count) { |i| {"path" => "test/case_#{i}_test.rb", "reason" => "changed"} }

  def selector_config
    tools = {"Selector" => tool(role: "selector", inputs: [], outputs: %w[tests fallback reason]), "Runner" => tool(inputs: ["tests"], outputs: ["ran"])}
    settings = Giraffe::Config.new(config.data.merge("workflow_tools" => tools), resolved: true)
    settings.pinned(Giraffe::Workflows::Library.new(settings).validate(form(nodes: plan_nodes)))
  end

  # One selector, and two steps that read its selection.
  def plan_nodes
    link = {"tests" => {"from" => {"node" => "w-select", "output" => "tests"}}}
    runners = %w[w-run w-later].map { |id| tool_node(id, label: "Runner", inputs: link, after: ["w-select"]) }
    [tool_node("w-select", label: "Selector"), *runners]
  end

  def start_run = Giraffe::Run.start(selector_config, ticket: {"id" => "T1", "title" => "Pick tests"})

  def select_tests(outputs, run: start_run, **extra)
    id = SecureRandom.uuid
    stored = Giraffe::Workflows::ToolStore.store(run.directory, attempt_id: id, outputs: outputs)
    run.tap { record(run, node: "w-select", fields: stored.merge(extra.transform_keys(&:to_s), "attempt_id" => id)) }
  end

  def record(run, node:, fields:)
    graph = run.coordinator.recorded_view(verify_blobs: false).fetch("state")
    subject = Giraffe::Workflows::Progress.new(state: run.state, graph: graph).subject(run.workflow["nodes"].find { |row| row["id"] == node })
    base = {"attempt_id" => SecureRandom.uuid, "iteration" => 1, "status" => "completed", "subject" => subject}
    run.checkpoint_entry("workflow_progress", key: node, value: base.merge(fields))
  end

  # The reading step as the engine records it: its tool's outputs, and a selection that lists tests either way.
  def finish_run(run, outputs:, listed:, node: "w-run")
    id = SecureRandom.uuid
    stored = Giraffe::Workflows::ToolStore.store(run.directory, attempt_id: id, outputs: outputs)
    record(run, node: node, fields: stored.merge("attempt_id" => id, "selection" => {"ran" => listed}, "finished_at" => Time.now.utc.iso8601(6)))
  end
end

class ObserverCatalogSelectorTest < Minitest::Test
  include CatalogSelectorHelpers

  def test_a_narrowed_selection_is_counted_without_its_paths
    run = select_tests({"tests" => paths(3), "fallback" => false, "reason" => "selected 3 tests"})
    finish_run(run, outputs: {"ran" => %w[a b]}, listed: %w[a b])
    assert_equal({"role" => "selector", "tool" => "Selector", "selected_count" => 3, "total_count" => 3, "truncated" => false,
                  "fallback" => false, "reason" => "selected 3 tests", "ran_count" => 2}, summary)
    refute_includes JSON.generate(read), "test/case_"
  end

  def test_a_truncated_selection_keeps_its_total
    run = select_tests({"tests" => paths(400), "fallback" => false})
    shown = read(run.id).dig("run", "nodes").find { |node| node["selector"] }.dig("selector", "tests").size
    assert_equal [shown, 400, true], summary.values_at("selected_count", "total_count", "truncated")
    assert_operator shown, :<, 400
  end

  def test_a_fallback_keeps_its_reason_and_claims_no_count_for_a_full_run
    run = select_tests({"tests" => [], "fallback" => true, "reason" => "audit_invalid: audit missing"})
    finish_run(run, outputs: {"pass" => true}, listed: ["full configured test set"])
    assert_equal [0, 0, true, "audit_invalid: audit missing"], summary.values_at("selected_count", "total_count", "fallback", "reason")
    refute summary.key?("ran_count")
  end

  def test_a_run_count_needs_the_tool_to_name_the_tests_it_ran
    run = select_tests({"tests" => paths(3), "fallback" => false})
    [{"pass" => true}, {"ran" => 3}, {"ran" => [1, 2]}].each do |outputs|
      finish_run(run, outputs: outputs, listed: %w[a b c])
      assert_equal [3, nil], summary.values_at("total_count", "ran_count")
    end
  end

  def test_only_the_last_step_to_read_the_selection_gives_the_run_count
    run = select_tests({"tests" => paths(3), "fallback" => false})
    finish_run(run, outputs: {"ran" => %w[a b]}, listed: %w[a b])
    assert_equal 2, summary["ran_count"]
    finish_run(run, outputs: {"pass" => true}, listed: %w[a b c], node: "w-later")
    refute summary.key?("ran_count")
  end

  def test_the_last_step_is_the_one_that_finished_last_whatever_the_plan_order
    run = select_tests({"tests" => paths(3), "fallback" => false})
    finish_run(run, outputs: {"pass" => true}, listed: %w[a b c], node: "w-later")
    finish_run(run, outputs: {"ran" => %w[a b]}, listed: %w[a b])
    assert_equal 2, summary["ran_count"]
  end

  def test_a_run_count_reads_an_offloaded_list
    names = Array.new(900) { |i| "test/a_long_enough_name_#{i}_test.rb" }
    run = select_tests({"tests" => paths(3), "fallback" => false})
    finish_run(run, outputs: {"ran" => names}, listed: names)
    refute run.state.dig("runtime", "workflow_progress", "w-run").key?("outputs")
    assert_equal 900, summary["ran_count"]
  end

  def test_a_selector_that_never_answered_is_a_fallback_with_its_code
    select_tests({}, reason_code: "selection_unavailable")
    assert_equal [0, true, "selection_unavailable"], summary.values_at("total_count", "fallback", "reason")
  end

  def test_a_tool_that_makes_no_fallback_claim_gets_none
    select_tests({"tests" => paths(1)})
    refute summary.key?("fallback")
    refute summary.key?("reason")
  end

  def test_a_reason_is_one_short_line_without_secrets_or_host_paths
    select_tests({"tests" => paths(400), "reason" => "bad ghp_#{'a' * 36}\n at /srv/example/audit.json #{'word ' * 100}"})
    reason = summary["reason"]
    assert reason.start_with?("bad [REDACTED] at audit.json word")
    assert_equal [200, false], [reason.size, reason.include?("\n")]
  end
end

class ObserverCatalogSelectorCurrencyTest < Minitest::Test
  include CatalogSelectorHelpers

  def test_a_selection_from_before_a_repair_is_not_reported
    run = select_tests({"tests" => paths(3), "fallback" => false})
    assert_equal 3, summary["total_count"]
    build(run)
    assert_equal [nil, nil], [summary, cli_selector]
  end

  def test_a_selection_made_for_the_built_candidate_is_reported
    run = start_run
    2.times { build(run) }
    select_tests({"tests" => paths(3), "fallback" => false}, run: run)
    assert_equal [3, 3], [summary["total_count"], cli_selector[:test_count]]
  end

  def test_the_total_and_fallback_match_the_cli_row
    [{"tests" => paths(5), "fallback" => false}, {"tests" => paths(400)}, {"tests" => [], "fallback" => true, "reason" => "plan_full: no"}].each do |outputs|
      select_tests(outputs)
      assert_equal cli_selector.values_at(:test_count, :fallback), summary.values_at("total_count", "fallback")
    end
  end

  def test_a_selected_row_has_the_same_summary
    run = select_tests({"tests" => paths(3), "fallback" => false})
    assert_equal rows, read(run.id)["runs"]
  end

  def test_a_run_whose_selector_has_not_started_has_no_summary
    start_run
    refute rows.first.key?("selector_summary")
  end

  private

  # A closed Build attempt with its manifest. Another one replaces the candidate that a selection was made for.
  def build(run)
    earlier = manifests(run).last
    attempt = emit_build(run, attempt: SecureRandom.uuid, phase: "start")
    artifact = store_artifact(run, metadata: manifest_metadata(attempt), content: {"candidate_sha" => sha_of(attempt)})
    replace(run, earlier: earlier, newer: artifact) if earlier
    emit_build(run, attempt: attempt, phase: "done")
  end

  def manifests(run) = run.store.artifact_log.read(artifacts_path(run), allow_empty: true).select { |row| row["e"] == "artifact" }
  def artifacts_path(run) = Giraffe::LocalStore.sibling(run.path, ".artifacts.jsonl")
  def identity(run) = {run_id: run.id, session: run.state["session"]}
  def sha_of(attempt) = Digest::SHA1.hexdigest(attempt)

  def emit_build(run, attempt:, phase:)
    iteration = run.events.count { |event| event["node"] == "BUILD" && event["phase"] == "done" } + 1
    run.store.event_log.emit(run.path, **identity(run), payload: {"e" => "node", "node" => "BUILD", "phase" => phase, "attempt_id" => attempt, "iteration" => iteration})
    attempt
  end

  def replace(run, earlier:, newer:)
    link = {"e" => "link", "link_id" => SecureRandom.uuid, "relation" => "supersedes", "reason" => "Repaired",
            "from_artifact_id" => newer["artifact_id"], "to_artifact_id" => earlier["artifact_id"]}
    run.store.artifact_log.emit(artifacts_path(run), **identity(run), execution_path: run.path, payload: link)
  end

  def manifest_metadata(attempt)
    {"family" => "build_manifest", "node" => "BUILD", "attempt_id" => attempt, "producer" => "build", "perspective" => "automated_check",
     "input_sha" => "a" * 40, "candidate_sha" => sha_of(attempt), "wake_id" => nil, "covered_outcomes" => [], "content_type" => "application/json"}
  end
end

class ObserverCatalogSelectorDamageTest < Minitest::Test
  include CatalogSelectorHelpers

  def test_a_missing_output_file_leaves_out_only_the_summary
    run = select_tests({"tests" => paths(400)})
    FileUtils.remove_entry(File.join(run.directory, "tool_outputs"))
    refute rows.first.key?("selector_summary")
    assert_equal 0.0, rows.first["settled_usd"]
  end

  def test_a_line_still_being_written_does_not_hide_the_summary
    run = select_tests({"tests" => paths(3)})
    File.write(run.path, '{"v":1,"e":"no', mode: "a")
    assert_equal 3, summary["total_count"]
  end

  def test_an_unsafe_corrupt_or_oversized_journal_leaves_out_only_the_summary
    [method(:link_artifacts), method(:corrupt_events), method(:grow_events)].each do |damage|
      damage.call(select_tests({"tests" => paths(3)}))
      assert(rows.none? { |row| row.key?("selector_summary") })
      assert(rows.all? { |row| row["settled_usd"] == 0.0 })
    end
  end

  private

  def link_artifacts(run)
    outside = File.join(dir, "outside.jsonl")
    File.write(outside, "")
    File.symlink(outside, Giraffe::LocalStore.sibling(run.path, ".artifacts.jsonl"))
  end

  def corrupt_events(run) = File.write(run.path, "not JSON\n")
  def grow_events(run) = File.truncate(run.path, Giraffe::Observer::SelectorSummary::MAX_JOURNAL_BYTES + 1)
end
