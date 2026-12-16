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
class ToolFixturesTest < Minitest::Test
  Invalid = Giraffe::Workflows::Invalid
  BUILD = File.expand_path("../evals/fixtures/build_fixture.sh", __dir__)
  ALL_SPECS = %w[spec/sorted_spec.rb spec/total_spec.rb spec/vendor_spec.rb].freeze
  SANDI_ARGV = ["env", "RUBOCOP_CACHE_ROOT=.giraffe/cache", "RUBOCOP_OPTS=--cache false", "bundle", "exec", "sandi"].freeze

  # What a gate needs of a run: its state, its configuration and an attempt record to write to.
  class FakeRun
    attr_reader :state, :config, :directory

    def initialize(directory, config)
      @directory = directory
      @config = config
      @state = {"config" => {"workflow_tools" => JSON.parse(JSON.generate(config["workflow_tools"] || {}))},
                "runtime" => {"workflow_progress" => {}}, "answers" => {}}
    end

    def use(nodes)
      steps = nodes.map { |node| node["id"] } + ["VERIFY"]
      @state["config"]["workflow_snapshot"] = {"digest" => "plan-digest", "contract" => Giraffe::Workflows::Contract::SIGNATURE,
                                               "nodes" => nodes, "steps" => steps}
    end

    def checkpoint_entry(section, key:, value:) = (@state["runtime"][section] ||= {})[key] = value
    def check_cancelled! = nil
  end

  class FakeGit
    def clean!(_worktree) = nil
    def read_only(_worktree) = yield

    def head(worktree)
      out, = Open3.capture2("git", "-C", worktree, "rev-parse", "HEAD")
      out.strip
    end
  end

  Services = Struct.new(:git, :checks)

  def setup
    @root = Dir.mktmpdir("giraffe-tool-fixture-")
  end

  def teardown = FileUtils.remove_entry(@root)

  def build(scenario)
    dir = File.join(@root, SecureRandom.hex(4), "worktree")
    assert system("bash", BUILD, scenario, dir, out: File::NULL, err: File::NULL), "build_fixture.sh #{scenario} failed"
    dir
  end

  def git(dir, *args)
    out, status = Open3.capture2e("git", "-C", dir, *args)
    assert status.success?, out
    out.strip
  end

  def change_candidate(dir, path, content)
    File.write(File.join(dir, path), content)
    git(dir, "add", "-A")
    git(dir, "commit", "-qm", "change #{SecureRandom.hex(2)}")
  end

  # The repository's own configuration, with the interpreter the fixture leaves as `ruby` made absolute.
  def registry(dir)
    data = JSON.parse(File.read(File.join(dir, ".tools", "registry.json")))
    swap = ->(argv) { argv.first == "ruby" ? [RbConfig.ruby, *argv.drop(1)] : argv }
    data["checks"] = data["checks"].map(&swap)
    data["workflow_checks"] = data["workflow_checks"].transform_values(&swap) if data["workflow_checks"]
    data["workflow_tools"] = data["workflow_tools"].transform_values { |tool| tool.merge("argv" => swap.call(tool["argv"])) }
    data
  end

  def variant(dir, name) = File.write(File.join(dir, ".harness", "selector_variant"), "#{name}\n")

  def start(dir, nodes, **config)
    run = FakeRun.new(File.dirname(dir), registry(dir).merge(config.transform_keys(&:to_s)))
    run.use(nodes)
    run
  end

  def services = Services.new(FakeGit.new, Giraffe::Checks.new({"sandbox_checks" => false, "check_timeout" => 60}))

  def graph(run)
    sha = FakeGit.new.head(File.join(run.directory, "worktree"))
    {"artifacts" => [{"family" => "build_manifest", "status" => "current", "candidate_sha" => sha}], "attempts" => {}, "edges" => []}
  end

  def progress(run) = Giraffe::Workflows::Progress.new(state: run.state, graph: graph(run))
  def gate(run, node) = Giraffe::Workflows::Gate.new(run: run, services: services, node: node, progress: progress(run)).execute
  def record(run, node) = run.state.dig("runtime", "workflow_progress", node["id"])

  def selector_node
    {"id" => "w-select", "name" => "Select tests", "kind" => "tool", "tool" => "Selector",
     "inputs" => {"candidate" => {"value" => "fixture"}}, "after" => [], "before" => "VERIFY"}
  end

  def specs_node
    {"id" => "w-specs", "name" => "Run specs", "kind" => "tool", "tool" => "Spec runner",
     "inputs" => {"tests" => {"from" => {"node" => "w-select", "output" => "tests"}}}, "after" => ["w-select"], "before" => "VERIFY"}
  end

  def sandi_node
    {"id" => "w-sandi", "name" => "Sandi", "kind" => "tool", "tool" => "Sandi", "inputs" => {}, "after" => [], "before" => "VERIFY"}
  end

  def selector_run(dir, **config) = start(dir, [selector_node, specs_node], **config)

  def library(dir, settings = registry(dir))
    data = Giraffe::Config::DEFAULTS.merge("store" => "local", "repo" => @root, "runs_dir" => File.join(@root, "runs"),
                                           "github_repo" => "example/app", "spec_command" => ["ruby", "{spec}"]).merge(settings)
    Giraffe::Workflows::Library.new(Giraffe::Config.new(data))
  end

  def form(nodes)
    Giraffe::Workflows::Compiler::BASE.merge("id" => "local", "scope" => "personal", "version" => 0, "name" => "My flow", "nodes" => nodes)
  end

  # ---- the selector example ------------------------------------------------------------------------------------

  def test_a_selection_for_this_candidate_narrows_the_specs_and_keeps_the_required_checks
    dir = build("tool-selector")
    run = selector_run(dir)
    gate(run, selector_node)
    gate(run, specs_node)

    chosen = record(run, selector_node)
    assert_equal({"tests" => [{"path" => "spec/total_spec.rb", "reason" => "covers total_cents in lib/acme/vendor_list.rb, which the candidate changed"}]},
                 chosen["outputs"])
    ran = record(run, specs_node)
    assert_equal "completed", ran["status"]
    assert_equal "Ran 1 selected test(s)", ran["result"]
    assert_equal "applied", ran["selection"]["status"]
    assert_equal ["spec/total_spec.rb"], ran["selection"]["ran"]
    assert_equal chosen["outputs"]["tests"], ran["selection"]["selected"]
    assert_equal({"tests" => ["spec/total_spec.rb"]}, ran["resolved_inputs"])
    assert_equal "1.0.0", ran["tool_version"]
    assert_equal ran["selection"]["ran"], ran["outputs"]["ran"]
    assert_equal true, ran["outputs"]["pass"]
    # The required check ran in addition to the selected spec, though the selector never named it.
    assert_equal 1, ran["required_checks"].size
    assert_equal 0, ran["required_checks"].first["exit_code"]
    assert_equal "Required check 1", ran["required_checks"].first["label"]
    refute ran["required_checks"].first.key?("command")
  end

  # Documented behavior: required checks run for a node that reads a linked selection. A test node with no
  # linked input runs its full set and records no required checks of its own.
  def test_a_spec_node_with_no_linked_selection_runs_the_full_set_and_records_no_required_checks
    dir = build("tool-selector")
    node = specs_node.merge("inputs" => {}, "after" => [])
    run = start(dir, [node])
    gate(run, node)

    ran = record(run, node)
    assert_equal "completed", ran["status"]
    assert_equal ALL_SPECS, ran["outputs"]["ran"]
    assert_nil ran["required_checks"]
    assert_nil ran["selection"]
  end

  def test_a_red_required_check_stops_the_spec_node_whatever_the_selector_chose
    dir = build("tool-selector")
    FileUtils.touch(File.join(dir, ".harness", "required_fail"))
    run = selector_run(dir)
    gate(run, selector_node)
    error = assert_raises(Giraffe::Error) { gate(run, specs_node) }
    assert_match(/required_checks_failed/, error.message)
    assert_equal "failed", record(run, specs_node)["status"]
    assert_equal 1, record(run, specs_node)["required_checks"].first["exit_code"]
  end

  def test_empty_invalid_unavailable_and_stale_selections_fall_back_to_the_full_set_with_a_visible_reason
    {"empty" => "selection_empty", "invalid" => "selection_invalid", "unavailable" => "selection_unavailable",
     "stale" => "selection_invalid"}.each do |name, code|
      dir = build("tool-selector")
      variant(dir, name)
      run = selector_run(dir)
      gate(run, selector_node)
      gate(run, specs_node)

      ran = record(run, specs_node)
      assert_equal "completed", ran["status"], name
      assert_equal "fallback", ran["selection"]["status"], name
      assert_equal code, ran["selection"]["reason_code"], name
      assert_equal "ran the full configured test set", ran["selection"]["action"], name
      assert_equal ALL_SPECS, ran["selection"]["ran"], name
      refute_empty ran["selection"]["ran"], name
      assert_equal "Ran the full test set (#{code})", ran["result"], name
      refute_equal "Tool completed", ran["result"], name
      assert_equal 1, ran["required_checks"].size, name
    end
  end

  def test_a_selection_for_an_earlier_candidate_is_stale_and_a_changed_candidate_is_retested
    dir = build("tool-selector")
    run = selector_run(dir)
    gate(run, selector_node)
    first = record(run, selector_node)["candidate_sha"]

    change_candidate(dir, "lib/acme/vendor.rb", File.read(File.join(dir, "lib/acme/vendor.rb")) + "# changed\n")
    gate(run, specs_node)
    stale = record(run, specs_node)
    assert_equal "selection_stale", stale["selection"]["reason_code"]
    assert_equal ALL_SPECS, stale["selection"]["ran"]
    refute_equal first, stale["candidate_sha"]

    gate(run, selector_node)
    again = record(run, selector_node)
    assert_equal 2, again["iteration"]
    assert_equal stale["candidate_sha"], again["candidate_sha"]
    assert_equal 1, again["history"].size

    gate(run, specs_node)
    fresh = record(run, specs_node)
    assert_equal "applied", fresh["selection"]["status"]
    assert_equal ["spec/total_spec.rb"], fresh["selection"]["ran"]
    assert_equal 2, fresh["iteration"]
    assert_equal fresh["candidate_sha"], again["candidate_sha"]
  end

  def test_a_tool_past_its_limits_or_emitting_an_undeclared_output_is_stopped_and_never_a_pass
    cases = {"slow" => ["selection_unavailable", /tool_unavailable/, {"Selector" => {"timeout_seconds" => 1, "max_output_bytes" => 10_000}}],
             "huge" => ["selection_unavailable", /tool_unavailable/, {}],
             "undeclared" => ["selection_invalid", /output_invalid/, {}]}
    cases.each do |name, (code, message, limits)|
      dir = build("tool-selector")
      variant(dir, name)
      tools = registry(dir)["workflow_tools"]
      limits.each { |label, value| tools[label] = tools[label].merge("limits" => value) }

      # Read by a spec node: the selector completes without outputs and the specs run in full.
      run = selector_run(dir, "workflow_tools" => tools)
      gate(run, selector_node)
      assert_equal code, record(run, selector_node)["reason_code"], name
      assert_empty record(run, selector_node)["outputs"], name
      gate(run, specs_node)
      assert_equal code, record(run, specs_node)["selection"]["reason_code"], name
      assert_equal ALL_SPECS, record(run, specs_node)["selection"]["ran"], name

      # Read by nothing: the gate stops with the reason.
      alone = start(dir, [selector_node], "workflow_tools" => tools)
      error = assert_raises(Giraffe::Error, name) { gate(alone, selector_node) }
      assert_match(message, error.message, name)
      assert_equal "failed", record(alone, selector_node)["status"], name
    end
  end

  def test_declared_capabilities_not_granted_are_what_the_sandbox_is_asked_for
    dir = build("tool-selector")
    sandbox = Class.new do
      attr_reader :calls

      def initialize = @calls = []

      def wrap(argv, cwd:, network:, writes: false)
        @calls << {"network" => network, "writes" => writes}
        argv
      end
    end.new
    checks = Giraffe::Checks.new({"sandbox_checks" => true}, sandbox: sandbox)
    tool = registry(dir)["workflow_tools"]["Selector"]
    assert_equal "ok", checks.run_tool(dir, tool: tool)["status"]
    assert_equal [{"network" => false, "writes" => false}], sandbox.calls
  end

  # ---- the Sandi example ---------------------------------------------------------------------------------------

  def test_sandi_blocks_with_evidence_then_passes_after_a_candidate_change
    dir = build("tool-sandi")
    run = start(dir, [sandi_node])
    assert_equal 1, registry(dir)["workflow_tools"].size

    error = assert_raises(Giraffe::Error) { gate(run, sandi_node) }
    assert_match(%r{tool_blocked: Sandi failed in lib/acme/report\.rb; fix them, then recheck}, error.message)
    failed = record(run, sandi_node)
    assert_equal "failed", failed["status"]
    assert_equal false, failed["outputs"]["pass"]
    assert_equal({"lib/acme/report.rb" => {"current" => 1, "baseline" => 0}}, failed["evidence"]["counts"])
    assert_equal ["lib/acme/report.rb"], failed["evidence"]["regressed"]
    refute_empty failed["evidence"]["excerpt"]
    blocked = assert_raises(Invalid) { progress(run).assert_ready!("VERIFY") }
    assert_equal "VERIFY requires Sandi.", blocked.message

    change_candidate(dir, "lib/acme/report.rb", <<~RB)
      module Acme
        class Report
          def title = "Vendor ledger report"
        end
      end
    RB
    gate(run, sandi_node)
    passed = record(run, sandi_node)
    assert_equal "completed", passed["status"]
    assert_equal "Tool completed", passed["result"]
    assert_equal 2, passed["iteration"]
    assert_equal true, passed["outputs"]["pass"]
    refute_equal failed["candidate_sha"], passed["candidate_sha"]
    assert_equal ["failed"], passed["history"].map { |row| row["status"] }
    progress(run).assert_ready!("VERIFY")
  end

  def test_the_sandi_fixture_has_no_selector_and_neither_fixture_has_a_remote
    sandi = build("tool-sandi")
    Dir.glob(File.join(sandi, "**", "*"), File::FNM_DOTMATCH).each do |path|
      next if File.directory?(path) || path.include?("/.git/") || path.include?("/.harness/")
      refute_match(/selector/i, File.read(path), "#{path} mentions a selector")
    end
    assert_equal ["Sandi"], registry(sandi)["workflow_tools"].keys
    selector = build("tool-selector")
    [sandi, selector].each do |dir|
      assert_empty git(dir, "remote")
      registry(dir)["workflow_tools"].each_value { |tool| assert_equal({"network" => false, "writes" => false}, tool["capabilities"]) }
    end
  end

  def test_the_required_sandi_check_blocks_a_regression_and_passes_the_baseline
    dir = build("tool-sandi")
    config = registry(dir)
    checks = Giraffe::Checks.new({"sandbox_checks" => false, "check_timeout" => 60})
    assert_equal [1], checks.run(dir, commands: config["checks"]).map { |row| row["exit_code"] }
    assert_equal config["checks"].first, config["workflow_checks"]["Sandi"]
    File.write(File.join(dir, "lib/acme/report.rb"), "module Acme\n  class Report; end\nend\n")
    assert_equal [0], checks.run(dir, commands: config["checks"]).map { |row| row["exit_code"] }
  end

  def test_the_existing_sandi_configuration_is_unchanged_and_needs_no_tool_registration
    path = File.expand_path("../docs/giraffe-local.json", __dir__)
    config = JSON.parse(File.read(path))
    assert_equal SANDI_ARGV, config["checks"][1]
    assert_equal SANDI_ARGV, config["workflow_checks"]["Sandi"]
    refute config.key?("workflow_tools")
    Giraffe::Workflows::Settings.validate!(config)
    assert_equal SANDI_ARGV, Giraffe::Workflows::Contract.checks(config)["Check 2"]
    assert_includes Giraffe::Workflows::Contract.check_names(config), "Sandi"
    assert_empty Giraffe::Workflows::Contract.catalog(config)["tools"]
    assert_equal SANDI_ARGV.last, File.read(File.expand_path("../.github/workflows/test.yml", __dir__))[/bundle exec (sandi)/, 1]
  end

  def test_a_repository_that_only_requires_sandi_as_a_check_still_validates_a_check_node
    dir = build("tool-sandi")
    lib = library(dir, registry(dir).except("workflow_tools"))
    node = {"id" => "w-sandi", "name" => "Sandi", "kind" => "check", "check" => "Sandi", "after" => [], "before" => "VERIFY"}
    lib.validate(form([node]))
    assert_raises(Invalid) { lib.validate(form([node.merge("check" => "Other")])) }
  end

  # ---- registry validation, rejections and pinning ---------------------------------------------------------------

  def test_the_fixture_registries_are_valid_and_malformed_entries_are_rejected
    %w[tool-selector tool-sandi].each do |scenario|
      dir = build(scenario)
      Giraffe::Workflows::Settings.validate!(registry(dir))
      label, tool = registry(dir)["workflow_tools"].first
      bad = [tool.merge("version" => " "), tool.merge("argv" => []), tool.merge("inputs" => ["Bad Input"]),
             tool.merge("outputs" => tool["outputs"] + [tool["outputs"].first]), tool.merge("capabilities" => {"network" => "no", "writes" => false}),
             tool.merge("limits" => {"timeout_seconds" => 0, "max_output_bytes" => 10}), tool.merge("shell" => "ls"), tool.except("outputs")]
      bad.each do |entry|
        assert_raises(Invalid, "#{scenario}: #{entry}") { Giraffe::Workflows::Settings.validate!("workflow_tools" => {label => entry}) }
      end
    end
  end

  def test_a_panel_or_model_cannot_add_a_command_or_an_unregistered_tool
    lib = library(build("tool-selector"))
    ok = [selector_node, specs_node]
    lib.validate(form(ok))
    [{"argv" => ["sh"]}, {"command" => "ls"}, {"env" => {"A" => "b"}}, {"cwd" => "/"}, {"shell" => "ls"}].each do |extra|
      assert_raises(Invalid, extra.to_s) { lib.validate(form([selector_node.merge(extra)])) }
    end
    error = assert_raises(Invalid) { lib.validate(form([selector_node.merge("tool" => "Unregistered")])) }
    assert_equal "Select a registered tool.", error.message
    assert_raises(Invalid) { lib.validate(form([selector_node.merge("inputs" => {"extra" => {"value" => "x"}})])) }
    link = specs_node["inputs"]["tests"]["from"]
    assert_raises(Invalid) { lib.validate(form([selector_node, specs_node.merge("inputs" => {"tests" => {"from" => link.merge("output" => "undeclared")}})])) }
  end

  def test_a_tool_that_changed_after_launch_is_refused_not_substituted
    dir = build("tool-sandi")
    changes = {
      "version" => ->(tool) { tool.merge("version" => "2.0.0") },
      "inputs" => ->(tool) { tool.merge("inputs" => ["extra"]) },
      "outputs" => ->(tool) { tool.merge("outputs" => tool["outputs"] + ["extra"]) },
      "capabilities" => ->(tool) { tool.merge("capabilities" => {"network" => true, "writes" => false}) },
      "argv" => ->(tool) { tool.merge("argv" => tool["argv"] + ["--extra"]) },
      "limits" => ->(tool) { tool.merge("limits" => {"timeout_seconds" => 1, "max_output_bytes" => 1}) }
    }
    changes.each do |name, change|
      run = start(dir, [sandi_node])
      run.config["workflow_tools"]["Sandi"] = change.call(run.config["workflow_tools"]["Sandi"])
      error = assert_raises(Giraffe::Error, name) { gate(run, sandi_node) }
      assert_match(/tool_changed/, error.message, name)
      assert_equal "failed", record(run, sandi_node)["status"], name
      assert_nil record(run, sandi_node)["outputs"], name
    end
    removed = start(dir, [sandi_node])
    removed.config["workflow_tools"].delete("Sandi")
    assert_match(/tool_changed/, assert_raises(Giraffe::Error) { gate(removed, sandi_node) }.message)
  end

  def test_general_linked_tool_outputs_pass_through_as_json_and_fail_closed_when_unavailable
    dir = build("tool-sandi")
    change_candidate(dir, "lib/acme/report.rb", "module Acme\n  class Report\n    def title = 'ok'\n  end\nend\n")
    reporter_script = File.join(dir, ".tools", "summarize.rb")
    File.write(reporter_script, <<~RB)
      require "json"
      arg = ARGV.find { |v| v.start_with?("--baseline_counts=") }
      abort "missing input" unless arg
      counts = JSON.parse(arg.delete_prefix("--baseline_counts="))
      puts JSON.generate("keys" => counts.keys.sort)
    RB
    git(dir, "add", "-A")
    git(dir, "commit", "-qm", "add reporter tool")
    tools = registry(dir)["workflow_tools"].merge(
      "Reporter" => {"version" => "1.0.0", "role" => "tool", "argv" => [RbConfig.ruby, ".tools/summarize.rb"],
                     "inputs" => ["baseline_counts"], "outputs" => ["keys"],
                     "capabilities" => {"network" => false, "writes" => false},
                     "limits" => {"timeout_seconds" => 20, "max_output_bytes" => 10_000}}
    )
    reporter = {"id" => "w-report", "name" => "Report", "kind" => "tool", "tool" => "Reporter",
                "inputs" => {"baseline_counts" => {"from" => {"node" => "w-sandi", "output" => "counts"}}},
                "after" => ["w-sandi"], "before" => "VERIFY"}
    run = start(dir, [sandi_node, reporter], "workflow_tools" => tools)
    gate(run, sandi_node)
    gate(run, reporter)
    assert_equal "completed", record(run, reporter)["status"]
    assert_equal({"keys" => []}, record(run, reporter)["outputs"])

    stale_run = start(dir, [sandi_node, reporter], "workflow_tools" => tools)
    err = assert_raises(Giraffe::Error) { gate(stale_run, reporter) }
    assert_match(/input_unavailable/, err.message)
  end

  def test_failing_non_selector_runner_stays_failed_even_when_downstream_links_its_output
    dir = build("tool-selector")
    tools = registry(dir)["workflow_tools"].merge(
      "Unit runner" => {"version" => "1.0.0", "role" => "test_runner", "argv" => [RbConfig.ruby, "-e", "exit 2"],
                        "inputs" => [], "outputs" => ["ran"], "capabilities" => {"network" => false, "writes" => false},
                        "limits" => {"timeout_seconds" => 10, "max_output_bytes" => 10_000}},
      "Integration" => {"version" => "1.0.0", "role" => "test_runner", "argv" => [RbConfig.ruby, "-e", 'puts "{\"ok\":true}"'],
                        "inputs" => ["prev"], "outputs" => ["ok"], "capabilities" => {"network" => false, "writes" => false},
                        "limits" => {"timeout_seconds" => 10, "max_output_bytes" => 10_000}}
    )
    unit = {"id" => "w-unit", "name" => "Units", "kind" => "tool", "tool" => "Unit runner", "inputs" => {}, "after" => [], "before" => "VERIFY"}
    integ = {"id" => "w-integ", "name" => "Integration", "kind" => "tool", "tool" => "Integration",
             "inputs" => {"prev" => {"from" => {"node" => "w-unit", "output" => "ran"}}}, "after" => ["w-unit"], "before" => "VERIFY"}
    run = start(dir, [unit, integ], "workflow_tools" => tools)
    err = assert_raises(Giraffe::Error) { gate(run, unit) }
    assert_match(/tool_unavailable/, err.message)
    assert_equal "failed", record(run, unit)["status"]
  end

  def test_missing_selector_executable_falls_back_for_linked_runner_and_fails_standalone
    dir = build("tool-selector")
    tools = registry(dir)["workflow_tools"]
    tools["Selector"] = tools["Selector"].merge("argv" => ["/nonexistent/selector-bin"])
    run = selector_run(dir, "workflow_tools" => tools)
    gate(run, selector_node)
    assert_equal "selection_unavailable", record(run, selector_node)["reason_code"]
    gate(run, specs_node)
    assert_equal "fallback", record(run, specs_node)["selection"]["status"]
    assert_equal "selection_unavailable", record(run, specs_node)["selection"]["reason_code"]
    assert_equal ALL_SPECS, record(run, specs_node)["selection"]["ran"]

    alone = start(dir, [selector_node], "workflow_tools" => tools)
    err = assert_raises(Giraffe::Error) { gate(alone, selector_node) }
    assert_match(/tool_unavailable/, err.message)
    assert_equal "failed", record(alone, selector_node)["status"]
  end

  def test_zero_executed_tests_on_linked_runner_fails_gate_for_both_selection_and_fallback
    %w[ok empty].each do |mode|
      dir = build("tool-selector")
      variant(dir, mode)
      tools = registry(dir)["workflow_tools"]
      tools["Spec runner"] = tools["Spec runner"].merge("argv" => [RbConfig.ruby, "-e", 'puts "{\"ran\":[],\"pass\":true}"', "--"])
      run = selector_run(dir, "workflow_tools" => tools)
      gate(run, selector_node)
      err = assert_raises(Giraffe::Error, mode) { gate(run, specs_node) }
      assert_match(/zero_tests_run/, err.message, mode)
      failed = record(run, specs_node)
      assert_equal "failed", failed["status"], mode
      assert_empty failed["selection"]["ran"], mode
      assert_equal "selection_empty", failed["selection"]["reason_code"], mode if mode == "empty"
    end
  end
end
