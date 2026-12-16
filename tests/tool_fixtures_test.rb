# frozen_string_literal: true

require "fileutils"
require "json"
require "minitest/autorun"
require "open3"
require "rbconfig"
require "securerandom"
require "tmpdir"
require_relative "../lib/giraffe/control"
require_relative "../lib/giraffe/checks"
require_relative "../lib/giraffe/workflows/gate"

# Drives the selector and Sandi examples end to end against the disposable projects that
# evals/fixtures/build_fixture.sh builds. Nothing here reaches a tracker, a host or a real repository.
require_relative "support/core_tool_fixture"

class ToolFixturesTest < Minitest::Test
  include CoreToolFixture

  def test_a_selection_for_this_candidate_narrows_the_specs_and_keeps_the_required_checks
    run = run_selector_chain(build("tool-selector"))
    chosen = assert_selector_output(run: run)
    assert_spec_run(record(run, node: specs_node), chosen: chosen)
  end

  private def assert_spec_run(ran, chosen:)
    assert_selected_run(ran: ran, chosen: chosen)
    assert_resolved_spec_outputs(ran: ran)
    # The selector never named the required check.
    assert_required_check_is_recorded(ran: ran)
  end



  private def assert_selector_output(run:)
    chosen = record(run, node: selector_node)
    assert_equal({"tests" => [{"path" => "spec/total_spec.rb", "reason" => "covers total_cents in lib/acme/vendor_list.rb, which the candidate changed"}]},
                 chosen["outputs"])
    chosen
  end

  private def assert_selected_run(ran:, chosen:)
    assert_equal "completed", ran["status"]
    assert_equal "Ran 1 selected test(s)", ran["result"]
    assert_equal "applied", ran["selection"]["status"]
    assert_equal ["spec/total_spec.rb"], ran["selection"]["ran"]
    assert_equal chosen["outputs"]["tests"], ran["selection"]["selected"]
  end

  private def assert_resolved_spec_outputs(ran:)
    assert_equal({"tests" => ["spec/total_spec.rb"]}, ran["resolved_inputs"])
    assert_equal "1.0.0", ran["tool_version"]
    assert_equal ran["selection"]["ran"], ran["outputs"]["ran"]
    assert_equal true, ran["outputs"]["pass"]
  end

  private def assert_required_check_is_recorded(ran:)
    assert_equal 1, ran["required_checks"].size
    assert_equal 0, ran["required_checks"].first["exit_code"]
    assert_equal "Required check 1", ran["required_checks"].first["label"]
    refute ran["required_checks"].first.key?("command")
  end

  # Documented behavior: required checks run for a node that reads a linked selection. A test node with no
  # linked input runs its full set and records no required checks of its own.
  def test_a_spec_node_with_no_linked_selection_runs_the_full_set_and_records_no_required_checks
    node, run = run_unlinked_specs

    assert_full_unlinked_run(record(run, node: node))
  end

  private def assert_full_unlinked_run(ran)
    assert_equal "completed", ran["status"]
    assert_equal ALL_SPECS, ran["outputs"]["ran"]
    assert_nil ran["required_checks"]
    assert_nil ran["selection"]
  end

  private def run_unlinked_specs
    dir = build("tool-selector")
    node = specs_node.merge("inputs" => {}, "after" => [])
    run = start(dir, nodes: [node])
    gate(run, node: node)
    [node, run]
  end

  def test_a_red_required_check_stops_the_spec_node_whatever_the_selector_chose
    run = run_selector_with_failed_required_check
    error = assert_raises(Giraffe::Error) { gate(run, node: specs_node) }
    assert_match(/required_checks_failed/, error.message)
    assert_equal "failed", record(run, node: specs_node)["status"]
    assert_equal 1, record(run, node: specs_node)["required_checks"].first["exit_code"]
  end

  private def run_selector_with_failed_required_check
    dir = build("tool-selector")
    FileUtils.touch(File.join(dir, ".harness", "required_fail"))
    run = selector_run(dir)
    gate(run, node: selector_node)
    run
  end
end

class ToolSelectionFallbackTest < Minitest::Test
  include CoreToolFixture

  FALLBACK_CODES = {"empty" => "selection_empty", "invalid" => "selection_invalid", "unavailable" => "selection_unavailable",
                    "stale" => "selection_invalid"}.freeze

  def test_empty_invalid_unavailable_and_stale_selections_fall_back_to_the_full_set_with_a_visible_reason
    FALLBACK_CODES.each { |name, code| assert_selection_fallback(name, code: code) }
  end

  private def assert_selection_fallback(name, code:)
    run = run_selector_variant(name: name)
    ran = record(run, node: specs_node)
    assert_fallback_reason(ran: ran, name: name, code: code)
    assert_fallback_results(ran: ran, name: name, code: code)
  end

  private def run_selector_variant(name:)
    dir = build("tool-selector")
    variant(dir, name: name)
    run_selector_chain(dir)
  end

  private def assert_fallback_reason(ran:, name:, code:)
    assert_equal "completed", ran["status"], name
    assert_equal "fallback", ran["selection"]["status"], name
    assert_equal code, ran["selection"]["reason_code"], name
    assert_equal "ran the full configured test set", ran["selection"]["action"], name
  end

  private def assert_fallback_results(ran:, name:, code:)
    assert_equal ALL_SPECS, ran["selection"]["ran"], name
    refute_empty ran["selection"]["ran"], name
    assert_equal "Ran the full test set (#{code})", ran["result"], name
    refute_equal "Tool completed", ran["result"], name
    assert_equal 1, ran["required_checks"].size, name
  end

  def test_a_selection_for_an_earlier_candidate_is_stale_and_a_changed_candidate_is_retested
    dir = build("tool-selector")
    run = execute_selector(dir)
    stale = assert_old_selection_is_stale(dir: dir, run: run)
    again = assert_selector_rechecks_candidate(run: run, stale: stale)
    assert_specs_use_refreshed_selection(run: run, again: again)
  end

  private def assert_old_selection_is_stale(dir:, run:)
    first = record(run, node: selector_node)["candidate_sha"]
    change_candidate(dir, path: "lib/acme/vendor.rb", content: File.read(File.join(dir, "lib/acme/vendor.rb")) + "# changed\n")
    gate(run, node: specs_node)
    record(run, node: specs_node).tap { |stale| assert_stale_fallback(stale, first: first) }
  end

  private def assert_stale_fallback(stale, first:)
    assert_equal "selection_stale", stale["selection"]["reason_code"]
    assert_equal ALL_SPECS, stale["selection"]["ran"]
    refute_equal first, stale["candidate_sha"]
  end

  private def assert_selector_rechecks_candidate(run:, stale:)
    gate(run, node: selector_node)
    record(run, node: selector_node).tap { |again| assert_selector_retry(again, stale: stale) }
  end

  private def assert_selector_retry(again, stale:)
    assert_equal 2, again["iteration"]
    assert_equal stale["candidate_sha"], again["candidate_sha"]
    assert_equal 1, again["history"].size
  end

  private def assert_specs_use_refreshed_selection(run:, again:)
    gate(run, node: specs_node)
    assert_refreshed_selection(record(run, node: specs_node), again: again)
  end

  private def assert_refreshed_selection(fresh, again:)
    assert_equal "applied", fresh["selection"]["status"]
    assert_equal ["spec/total_spec.rb"], fresh["selection"]["ran"]
    assert_equal 2, fresh["iteration"]
    assert_equal fresh["candidate_sha"], again["candidate_sha"]
  end
end

class ToolSelectionLimitTest < Minitest::Test
  include CoreToolFixture

  SelectorFailure = Data.define(:name, :code, :message, :limits)
  SELECTOR_FAILURES = [
    SelectorFailure.new(name: "slow", code: "selection_unavailable", message: /tool_unavailable/,
                        limits: {"Selector" => {"timeout_seconds" => 1, "max_output_bytes" => 10_000}}),
    SelectorFailure.new(name: "huge", code: "selection_unavailable", message: /tool_unavailable/, limits: {}),
    SelectorFailure.new(name: "undeclared", code: "selection_invalid", message: /output_invalid/, limits: {})
  ].freeze

  def test_a_tool_past_its_limits_or_emitting_an_undeclared_output_is_stopped_and_never_a_pass
    SELECTOR_FAILURES.each { |scenario| assert_selector_failure(scenario) }
  end

  private def assert_selector_failure(scenario)
    dir, tools = selector_with_limits(name: scenario.name, limits: scenario.limits)
    run = assert_failed_selector(dir: dir, tools: tools, code: scenario.code, name: scenario.name)
    assert_linked_runner_falls_back(run: run, code: scenario.code, name: scenario.name)
    assert_standalone_selector_fails(dir: dir, tools: tools, name: scenario.name, message: scenario.message)
  end

  private def selector_with_limits(name:, limits:)
    dir = build("tool-selector")
    variant(dir, name: name)
    tools = registry(dir)["workflow_tools"]
    limits.each { |label, value| tools[label] = tools[label].merge("limits" => value) }
    [dir, tools]
  end

  private def assert_failed_selector(dir:, tools:, code:, name:)
    run = selector_run(dir, "workflow_tools" => tools)
    gate(run, node: selector_node)
    assert_equal code, record(run, node: selector_node)["reason_code"], name
    assert_empty record(run, node: selector_node)["outputs"], name
    run
  end

  private def assert_linked_runner_falls_back(run:, code:, name:)
    gate(run, node: specs_node)
    assert_equal code, record(run, node: specs_node)["selection"]["reason_code"], name
    assert_equal ALL_SPECS, record(run, node: specs_node)["selection"]["ran"], name
  end

  private def assert_standalone_selector_fails(dir:, tools:, name:, message:)
    alone = start(dir, nodes: [selector_node], "workflow_tools" => tools)
    error = assert_raises(Giraffe::Error, name) { gate(alone, node: selector_node) }
    assert_match(message, error.message, name)
    assert_equal "failed", record(alone, node: selector_node)["status"], name
  end

  class RecordingSandbox
    attr_reader :calls

    def initialize = @calls = []

    def wrap(argv, cwd:, network:, writes: false)
      calls << {"network" => network, "writes" => writes}
      argv
    end
  end

  def test_declared_capabilities_not_granted_are_what_the_sandbox_is_asked_for
    sandbox = RecordingSandbox.new
    assert_equal "ok", run_sandboxed_selector(build("tool-selector"), sandbox: sandbox)["status"]
    assert_equal [{"network" => false, "writes" => false}], sandbox.calls
  end

  private def run_sandboxed_selector(dir, sandbox:)
    checks = Giraffe::Checks.new({"sandbox_checks" => true}, sandbox: sandbox)
    checks.run_tool(dir, tool: registry(dir)["workflow_tools"]["Selector"])
  end
end

class SandiToolFixtureTest < Minitest::Test
  include CoreToolFixture

  def test_sandi_blocks_with_evidence_then_passes_after_a_candidate_change
    dir = build("tool-sandi")
    run = start(dir, nodes: [sandi_node])
    assert_equal 1, registry(dir)["workflow_tools"].size
    failed = sandi_failure_with_evidence(run)
    assert_sandi_recovers(dir, run: run, failed: failed)
  end

  private def sandi_failure_with_evidence(run)
    assert_sandi_blocks(run: run)
    failed = record(run, node: sandi_node)
    assert_equal "failed", failed["status"]
    assert_equal false, failed["outputs"]["pass"]
    failed.tap { |failure| assert_sandi_failure_evidence(failed: failure, run: run) }
  end

  private def assert_sandi_recovers(dir, run:, failed:)
    passed = fix_report_and_rerun_sandi(dir: dir, run: run)
    assert_sandi_passed(passed: passed)
    assert_verify_can_start(failed: failed, passed: passed, run: run)
  end

  private def assert_sandi_blocks(run:)
    error = assert_raises(Giraffe::Error) { gate(run, node: sandi_node) }
    assert_match(%r{tool_blocked: Sandi failed in lib/acme/report\.rb; fix them, then recheck}, error.message)
  end

  private def assert_sandi_failure_evidence(failed:, run:)
    assert_equal({"lib/acme/report.rb" => {"current" => 1, "baseline" => 0}}, failed["evidence"]["counts"])
    assert_equal ["lib/acme/report.rb"], failed["evidence"]["regressed"]
    refute_empty failed["evidence"]["excerpt"]
    blocked = assert_raises(Invalid) { progress(run).assert_ready!("VERIFY") }
    assert_equal "VERIFY requires Sandi.", blocked.message
  end

  FIXED_REPORT = <<~RB.freeze
      module Acme
        class Report
          def title = "Vendor ledger report"
        end
      end
    RB

  private def fix_report_and_rerun_sandi(dir:, run:)
    change_candidate(dir, path: "lib/acme/report.rb", content: FIXED_REPORT)
    gate(run, node: sandi_node)
    passed = record(run, node: sandi_node)
    passed
  end

  private def assert_sandi_passed(passed:)
    assert_equal "completed", passed["status"]
    assert_equal "Tool completed", passed["result"]
    assert_equal 2, passed["iteration"]
    assert_equal true, passed["outputs"]["pass"]
  end

  private def assert_verify_can_start(failed:, passed:, run:)
    refute_equal failed["candidate_sha"], passed["candidate_sha"]
    assert_equal ["failed"], passed["history"].map { |row| row["status"] }
    progress(run).assert_ready!("VERIFY")
  end
end

class SandiCommandFixtureTest < Minitest::Test
  include CoreToolFixture

  def test_the_sandi_fixture_has_no_selector_and_neither_fixture_has_a_remote
    sandi = build("tool-sandi")
    assert_sandi_has_no_selector(sandi)
    [sandi, build("tool-selector")].each { |dir| assert_local_fixture(dir) }
  end

  private def assert_local_fixture(dir)
    assert_empty git(dir, "remote")
    registry(dir)["workflow_tools"].each_value { |tool| assert_equal({"network" => false, "writes" => false}, tool["capabilities"]) }
  end

  private def assert_sandi_has_no_selector(sandi)
    Dir.glob(File.join(sandi, "**", "*"), File::FNM_DOTMATCH).each do |path|
      next if File.directory?(path) || path.include?("/.git/") || path.include?("/.harness/")
      refute_match(/selector/i, File.read(path), "#{path} mentions a selector")
    end
    assert_equal ["Sandi"], registry(sandi)["workflow_tools"].keys
  end

  Fixture = Data.define(:dir, :config, :checks)

  def test_the_required_sandi_check_blocks_a_regression_and_passes_the_baseline
    fixture = open_required_sandi_fixture
    assert_required_sandi_blocks(fixture)
    assert_required_sandi_passes(fixture)
  end

  private def open_required_sandi_fixture
    dir = build("tool-sandi")
    Fixture.new(dir: dir, config: registry(dir), checks: Giraffe::Checks.new({"sandbox_checks" => false, "check_timeout" => 60}))
  end

  private def assert_required_sandi_blocks(fixture)
    assert_equal [1], fixture.checks.run(fixture.dir, commands: fixture.config["checks"]).map { |row| row["exit_code"] }
    assert_equal fixture.config["checks"].first, fixture.config["workflow_checks"]["Sandi"]
  end

  private def assert_required_sandi_passes(fixture)
    File.write(File.join(fixture.dir, "lib/acme/report.rb"), "module Acme\n  class Report; end\nend\n")
    assert_equal [0], fixture.checks.run(fixture.dir, commands: fixture.config["checks"]).map { |row| row["exit_code"] }
  end

  def test_the_existing_sandi_configuration_is_unchanged_and_needs_no_tool_registration
    config = documented_sandi_config
    assert_sandi_discovered_without_tool_registration(config: config)
  end

  private def documented_sandi_config
    config = JSON.parse(File.read(File.expand_path("../docs/giraffe-local.json", __dir__)))
    assert_equal SANDI_ARGV, config["checks"][1]
    assert_equal SANDI_ARGV, config["workflow_checks"]["Sandi"]
    refute config.key?("workflow_tools")
    config
  end

  private def assert_sandi_discovered_without_tool_registration(config:)
    Giraffe::Workflows::Settings.validate!(config)
    assert_equal SANDI_ARGV, Giraffe::Workflows::Contract.checks(config)["Check 2"]
    assert_includes Giraffe::Workflows::Contract.check_names(config), "Sandi"
    assert_empty Giraffe::Workflows::Contract.catalog(config)["tools"]
    assert_equal SANDI_ARGV.last, File.read(File.expand_path("../.github/workflows/test.yml", __dir__))[/bundle exec (sandi)/, 1]
  end

  def test_a_repository_that_only_requires_sandi_as_a_check_still_validates_a_check_node
    dir = build("tool-sandi")
    lib = library(dir, settings: registry(dir).except("workflow_tools"))
    node = {"id" => "w-sandi", "name" => "Sandi", "kind" => "check", "check" => "Sandi", "after" => [], "before" => "VERIFY"}
    lib.validate(form([node]))
    assert_raises(Invalid) { lib.validate(form([node.merge("check" => "Other")])) }
  end
end

class ToolRegistryFixtureTest < Minitest::Test
  include CoreToolFixture

  def test_the_fixture_registries_are_valid_and_malformed_entries_are_rejected
    %w[tool-selector tool-sandi].each { |scenario| assert_registry_validation(scenario) }
  end

  private def assert_registry_validation(scenario)
    config = registry(build(scenario))
    Giraffe::Workflows::Settings.validate!(config)
    label, tool = config["workflow_tools"].first
    reject_malformed_tool_entries(tool: tool, scenario: scenario, label: label)
  end

  private def reject_malformed_tool_entries(tool:, scenario:, label:)
    malformed_tool_entries(tool).each do |entry|
      assert_raises(Invalid, "#{scenario}: #{entry}") { Giraffe::Workflows::Settings.validate!("workflow_tools" => {label => entry}) }
    end
  end

  private def malformed_tool_entries(tool)
    [tool.merge("version" => " "), tool.merge("argv" => []), tool.merge("inputs" => ["Bad Input"]),
     tool.merge("outputs" => tool["outputs"] + [tool["outputs"].first]), tool.merge("capabilities" => {"network" => "no", "writes" => false}),
     tool.merge("limits" => {"timeout_seconds" => 0, "max_output_bytes" => 10}), tool.merge("shell" => "ls"), tool.except("outputs")]
  end

  def test_a_panel_or_model_cannot_add_a_command_or_an_unregistered_tool
    lib = library(build("tool-selector"))
    ok = [selector_node, specs_node]
    lib.validate(form(ok))
    reject_model_supplied_commands(lib: lib)
    reject_unregistered_tools_and_inputs(lib: lib)
  end

  private def reject_model_supplied_commands(lib:)
    [{"argv" => ["sh"]}, {"command" => "ls"}, {"env" => {"A" => "b"}}, {"cwd" => "/"}, {"shell" => "ls"}].each do |extra|
      assert_raises(Invalid, extra.to_s) { lib.validate(form([selector_node.merge(extra)])) }
    end
  end

  private def reject_unregistered_tools_and_inputs(lib:)
    error = assert_raises(Invalid) { lib.validate(form([selector_node.merge("tool" => "Unregistered")])) }
    assert_equal "Select a registered tool.", error.message
    assert_raises(Invalid) { lib.validate(form([selector_node.merge("inputs" => {"extra" => {"value" => "x"}})])) }
    link = specs_node["inputs"]["tests"]["from"]
    assert_raises(Invalid) { lib.validate(form([selector_node, specs_node.merge("inputs" => {"tests" => {"from" => link.merge("output" => "undeclared")}})])) }
  end
end

class PinnedToolFixtureTest < Minitest::Test
  include CoreToolFixture

  def test_a_tool_that_changed_after_launch_is_refused_not_substituted
    dir = build("tool-sandi")
    PINNED_TOOL_CHANGES.each { |name, change| assert_changed_tool_refused(dir, name: name, change: change) }
    assert_removed_tool_refused(dir)
  end

  private def assert_removed_tool_refused(dir)
    removed = start(dir, nodes: [sandi_node])
    removed.config["workflow_tools"].delete("Sandi")
    assert_match(/tool_changed/, assert_raises(Giraffe::Error) { gate(removed, node: sandi_node) }.message)
  end

  PINNED_TOOL_CHANGES = {
    "version" => ->(tool) { tool.merge("version" => "2.0.0") },
    "inputs" => ->(tool) { tool.merge("inputs" => ["extra"]) },
    "outputs" => ->(tool) { tool.merge("outputs" => tool["outputs"] + ["extra"]) },
    "capabilities" => ->(tool) { tool.merge("capabilities" => {"network" => true, "writes" => false}) },
    "argv" => ->(tool) { tool.merge("argv" => tool["argv"] + ["--extra"]) },
    "limits" => ->(tool) { tool.merge("limits" => {"timeout_seconds" => 1, "max_output_bytes" => 1}) }
  }.freeze

  private def assert_changed_tool_refused(dir, name:, change:)
    run = start(dir, nodes: [sandi_node])
    run.config["workflow_tools"]["Sandi"] = change.call(run.config["workflow_tools"]["Sandi"])
    assert_pinned_tool_failed(run, name: name)
  end

  private def assert_pinned_tool_failed(run, name:)
    error = assert_raises(Giraffe::Error, name) { gate(run, node: sandi_node) }
    assert_match(/tool_changed/, error.message, name)
    assert_equal "failed", record(run, node: sandi_node)["status"], name
    assert_nil record(run, node: sandi_node)["outputs"], name
  end
end

class LinkedToolFixtureTest < Minitest::Test
  include CoreToolFixture

  def test_general_linked_tool_outputs_pass_through_as_json_and_fail_closed_when_unavailable
    dir = fixture_with_clean_sandi_report
    install_reporter_tool(dir: dir)
    tools = registered_reporter(dir: dir)
    assert_reporter_consumes_outputs(dir: dir, tools: tools)

    assert_missing_reporter_input_refused(dir: dir, reporter: REPORTER_NODE, tools: tools)
  end

  private def fixture_with_clean_sandi_report
    dir = build("tool-sandi")
    change_candidate(dir, path: "lib/acme/report.rb", content: "module Acme\n  class Report\n    def title = 'ok'\n  end\nend\n")
    dir
  end

  REPORTER_SOURCE = <<~RB.freeze
      require "json"
      arg = ARGV.find { |v| v.start_with?("--baseline_counts=") }
      abort "missing input" unless arg
      counts = JSON.parse(arg.delete_prefix("--baseline_counts="))
      puts JSON.generate("keys" => counts.keys.sort)
    RB

  private def install_reporter_tool(dir:)
    reporter_script = File.join(dir, ".tools", "summarize.rb")
    File.write(reporter_script, REPORTER_SOURCE)
    git(dir, "add", "-A")
    git(dir, "commit", "-qm", "add reporter tool")
  end

  REPORTER_TOOL = {"version" => "1.0.0", "role" => "tool", "argv" => [RbConfig.ruby, ".tools/summarize.rb"],
                   "inputs" => ["baseline_counts"], "outputs" => ["keys"],
                   "capabilities" => {"network" => false, "writes" => false},
                   "limits" => {"timeout_seconds" => 20, "max_output_bytes" => 10_000}}.freeze
  REPORTER_NODE = {"id" => "w-report", "name" => "Report", "kind" => "tool", "tool" => "Reporter",
                   "inputs" => {"baseline_counts" => {"from" => {"node" => "w-sandi", "output" => "counts"}}},
                   "after" => ["w-sandi"], "before" => "VERIFY"}.freeze

  private def registered_reporter(dir:)
    registry(dir)["workflow_tools"].merge("Reporter" => REPORTER_TOOL)
  end

  private def assert_reporter_consumes_outputs(dir:, tools:)
    run = start(dir, nodes: [sandi_node, REPORTER_NODE], "workflow_tools" => tools)
    gate(run, node: sandi_node)
    gate(run, node: REPORTER_NODE)
    assert_equal "completed", record(run, node: REPORTER_NODE)["status"]
    assert_equal({"keys" => []}, record(run, node: REPORTER_NODE)["outputs"])
  end

  private def assert_missing_reporter_input_refused(dir:, reporter:, tools:)
    stale_run = start(dir, nodes: [sandi_node, reporter], "workflow_tools" => tools)
    err = assert_raises(Giraffe::Error) { gate(stale_run, node: reporter) }
    assert_match(/input_unavailable/, err.message)
  end
end

class MissingToolFixtureTest < Minitest::Test
  include CoreToolFixture

  def test_failing_non_selector_runner_stays_failed_even_when_downstream_links_its_output
    dir = build("tool-selector")
    unit, run = fixture_with_unavailable_unit_runner(dir: dir, tools: runner_chain_tools(dir: dir))
    err = assert_raises(Giraffe::Error) { gate(run, node: unit) }
    assert_match(/tool_unavailable/, err.message)
    assert_equal "failed", record(run, node: unit)["status"]
  end

  RUNNER_CHAIN_TOOLS = {
      "Unit runner" => {"version" => "1.0.0", "role" => "test_runner", "argv" => [RbConfig.ruby, "-e", "exit 2"],
                      "inputs" => [], "outputs" => ["ran"], "capabilities" => {"network" => false, "writes" => false},
                      "limits" => {"timeout_seconds" => 10, "max_output_bytes" => 10_000}},
    "Integration" => {"version" => "1.0.0", "role" => "test_runner", "argv" => [RbConfig.ruby, "-e", 'puts "{\"ok\":true}"'],
                      "inputs" => ["prev"], "outputs" => ["ok"], "capabilities" => {"network" => false, "writes" => false},
                      "limits" => {"timeout_seconds" => 10, "max_output_bytes" => 10_000}}
  }.freeze

  private def runner_chain_tools(dir:)
    registry(dir)["workflow_tools"].merge(RUNNER_CHAIN_TOOLS)
  end

  private def fixture_with_unavailable_unit_runner(dir:, tools:)
    unit = {"id" => "w-unit", "name" => "Units", "kind" => "tool", "tool" => "Unit runner", "inputs" => {}, "after" => [], "before" => "VERIFY"}
    integ = {"id" => "w-integ", "name" => "Integration", "kind" => "tool", "tool" => "Integration",
             "inputs" => {"prev" => {"from" => {"node" => "w-unit", "output" => "ran"}}}, "after" => ["w-unit"], "before" => "VERIFY"}
    run = start(dir, nodes: [unit, integ], "workflow_tools" => tools)
    [unit, run]
  end

  def test_missing_selector_executable_falls_back_for_linked_runner_and_fails_standalone
    dir = build("tool-selector")
    tools, run = run_with_missing_selector(dir: dir)
    assert_missing_selector_fallback(run: run)

    assert_missing_standalone_selector_fails(dir: dir, tools: tools)
  end

  private def run_with_missing_selector(dir:)
    tools = registry(dir)["workflow_tools"]
    tools["Selector"] = tools["Selector"].merge("argv" => ["/nonexistent/selector-bin"])
    run = selector_run(dir, "workflow_tools" => tools)
    [tools, run]
  end

  private def assert_missing_selector_fallback(run:)
    gate(run, node: selector_node)
    assert_equal "selection_unavailable", record(run, node: selector_node)["reason_code"]
    gate(run, node: specs_node)
    assert_unavailable_selection(record(run, node: specs_node)["selection"])
  end

  private def assert_unavailable_selection(selection)
    assert_equal "fallback", selection["status"]
    assert_equal "selection_unavailable", selection["reason_code"]
    assert_equal ALL_SPECS, selection["ran"]
  end

  private def assert_missing_standalone_selector_fails(dir:, tools:)
    alone = start(dir, nodes: [selector_node], "workflow_tools" => tools)
    err = assert_raises(Giraffe::Error) { gate(alone, node: selector_node) }
    assert_match(/tool_unavailable/, err.message)
    assert_equal "failed", record(alone, node: selector_node)["status"]
  end
end

class EmptySpecRunFixtureTest < Minitest::Test
  include CoreToolFixture

  def test_zero_executed_tests_on_linked_runner_fails_gate_for_both_selection_and_fallback
    %w[ok empty].each do |mode|
      run = run_selector_without_tests(mode: mode)
      assert_zero_executed_tests_fails(mode: mode, run: run)
    end
  end

  private def run_selector_without_tests(mode:)
    dir = build("tool-selector")
    variant(dir, name: mode)
    tools = registry(dir)["workflow_tools"]
    tools["Spec runner"] = tools["Spec runner"].merge("argv" => [RbConfig.ruby, "-e", 'puts "{\"ran\":[],\"pass\":true}"', "--"])
    execute_selector(dir, "workflow_tools" => tools)
  end

  private def assert_zero_executed_tests_fails(mode:, run:)
    err = assert_raises(Giraffe::Error, mode) { gate(run, node: specs_node) }
    assert_match(/zero_tests_run/, err.message, mode)
    assert_empty_failed_run(record(run, node: specs_node), mode: mode)
  end

  private def assert_empty_failed_run(failed, mode:)
    assert_equal "failed", failed["status"], mode
    assert_empty failed["selection"]["ran"], mode
    assert_equal "selection_empty", failed["selection"]["reason_code"], mode if mode == "empty"
  end
end
