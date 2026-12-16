# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "json"
require "open3"
require_relative "../lib/giraffe/control"

# The panel mirrors the compiler's merge rules so it can explain a weakening
# override before saving. Identical fixtures must give identical outcomes.
class WorkflowMirrorParityTest < Minitest::Test
  Invalid = Giraffe::Workflows::Invalid
  RUNNER = File.expand_path("support/mirror_compile.mjs", __dir__)

  FIXTURES = [
    {node: "PLAN", parent: {"required_sections" => ["Rollback"]}, own: {"required_sections" => ["Migration"]}},
    {node: "PLAN", parent: {"required_sections" => ["Rollback"]}, own: {"required_sections" => ["Rollback", "Migration"]}},
    {node: "PLAN", parent: {"required_sections" => ["Rollback"]}, own: {"required_sections" => []}},
    {node: "PLAN", parent: {"prompt" => "Be brief."}, own: {"prompt" => "Cite files."}},
    {node: "PLAN", parent: {"model" => "@model"}, own: {"model" => "@model"}},
    {node: "PLAN", parent: {"model" => "@model"}, own: {"model" => "@other_model"}},
    {node: "PLAN", parent: {"budget" => 1.0}, own: {"budget" => 0.5}},
    {node: "PLAN", parent: {"budget" => 0.5}, own: {"budget" => 1.0}},
    {node: "PLAN", parent: {}, own: {"required_sections" => ["Migration"], "prompt" => "x"}},
    {node: "PLAN", parent: {"prompt" => "a"}, own: {}},
    {node: "DESC-SYNC", parent: {"attach_proof" => true}, own: {"attach_proof" => true}},
    {node: "DESC-SYNC", parent: {"attach_proof" => false}, own: {"attach_proof" => true}},
    {node: "DESC-SYNC", parent: {"attach_proof" => true}, own: {"attach_proof" => false}},
    {node: "DESC-SYNC", parent: {"attach_proof" => true}, own: {"evidence_sources" => ["verification"]}},
    {node: "DESC-SYNC", parent: {"evidence_sources" => ["verification"]}, own: {"evidence_sources" => ["validation"]}},
    {node: "DESC-SYNC", parent: {"proof_format" => "checklist"}, own: {"proof_format" => "bullets"}},
    {node: "PLAN", parent: {"output_format" => "detailed"}, own: {"output_format" => "standard"}},
    {node: "DESC-SYNC", parent: {"prompt" => "Attach demos"}, own: {"prompt" => "Attach shots"}},
    {node: "BUILD", parent: {"budget" => 1.0}, own: {"budget" => 1.0}},
    {node: "DESC-SYNC", parent: {"prompt" => "a"}, own: {"model" => "@model"}},
    {node: "DONE", parent: {}, own: {"prompt" => "x"}}
  ].freeze

  def setup
    @dir = Dir.mktmpdir("giraffe parity ")
    @config = Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => @dir, "runs_dir" => File.join(@dir, "runs"), "github_repo" => "example/app",
      "checks" => [["true"]], "spec_command" => ["ruby", "{spec}"], "workflow_models" => ["haiku"]
    ))
  end

  def teardown = FileUtils.remove_entry(@dir)

  def fixtures
    models = Giraffe::Workflows::Contract.models(@config)
    model = models.first
    other = models.find { |name| name != model } || model
    budget = @config["call_budget_usd"].to_f
    swap = lambda do |options|
      options.transform_values do |value|
        case value
        when "@model" then model
        when "@other_model" then other
        when Float then (value * budget).round(4)
        else value
        end
      end
    end
    FIXTURES.map { |f| {node: f[:node], parent: swap.call(f[:parent]), own: swap.call(f[:own])} }
  end

  def ruby_outcome(fixture)
    form = lambda do |id, scope, parent, settings|
      Giraffe::Workflows::Compiler::BASE.merge("id" => id, "name" => id, "scope" => scope, "parent" => parent,
                                               "version" => 0, "settings" => settings.empty? ? {} : {fixture[:node] => settings})
    end
    templates = {"proj" => form.call("proj", "project", "default", fixture[:parent]),
                 "me" => form.call("me", "personal", "proj", fixture[:own])}
    plan = Giraffe::Workflows::Compiler.new(config: @config, templates: templates).compile("me")
    {"ok" => true, "settings" => plan.dig("settings", fixture[:node])}
  rescue Invalid => e
    {"ok" => false, "message" => e.message}
  end

  def test_ruby_compiler_and_js_mirror_agree_on_identical_fixtures
    skip "node is not installed" unless system("node", "--version", out: File::NULL, err: File::NULL)
    cases = fixtures
    input = JSON.generate("declarations" => Giraffe::Workflows::Contract.catalog(@config)["declarations"], "fixtures" => cases)
    out, err, status = Open3.capture3("node", RUNNER, stdin_data: input)
    assert status.success?, err
    mirror = JSON.parse(out)
    cases.zip(mirror).each do |fixture, js|
      ruby = ruby_outcome(fixture)
      label = fixture.inspect
      assert_equal ruby["ok"], js["ok"], "#{label}: ruby=#{ruby.inspect} js=#{js.inspect}"
      if ruby["ok"]
        assert_equal ruby["settings"], js["settings"], label
      elsif ruby["message"].include?("cannot be weakened")
        assert_equal ruby["message"], js["message"], label
      end
    end
    assert_includes mirror.map { |r| r["ok"] }, false
    assert_includes mirror.map { |r| r["ok"] }, true
  end

  # The same idea for the graph rules the editor draws: connections, removals, skips and repair loops.
  JOINS = [{"from" => "VALIDATE", "to" => "DONE"}, {"from" => "REVIEW-APP", "to" => "DONE"}].freeze
  LOOP = {"trigger" => "VERIFY", "target" => "BUILD", "exit" => "checks_pass", "retries" => 2}.freeze
  SKIP = {"node" => "REVIEW-APP", "reason" => "No UI in this change"}.freeze
  PUBLISH = {"finish" => "PUBLISH"}.freeze

  GRAPH_FIXTURES = [
    {},
    PUBLISH.merge("edges" => [{"from" => "INVESTIGATE", "to" => "WORKTREE"}]),
    PUBLISH.merge("edges" => [{"from" => "VERIFY", "to" => "PUBLISH"}, {"from" => "REPRODUCE", "to" => "PUBLISH"}]),
    {"edges" => [{"from" => "VERIFY", "to" => "DESC-SYNC"}] + JOINS},
    {"skips" => [SKIP]},
    {"skips" => [{"node" => "INVESTIGATE", "reason" => "Known area"}, SKIP]},
    {"loops" => [LOOP]},
    {"loops" => [LOOP.merge("trigger" => "CI-WATCH", "retries" => 5)]},
    PUBLISH.merge("loops" => [LOOP]),
    {"finish" => "VERIFY", "loops" => [LOOP]},
    {"loops" => [LOOP], "skips" => [SKIP]},
    PUBLISH.merge("edges" => [{"from" => "BUILD", "to" => "BUILD"}]),
    PUBLISH.merge("edges" => [{"from" => "BUILD", "to" => "PLAN"}]),
    PUBLISH.merge("edges" => [{"from" => "NOPE", "to" => "PLAN"}]),
    PUBLISH.merge("edges" => [{"from" => "PLAN", "to" => "NOPE"}]),
    PUBLISH.merge("edges" => [{"from" => "INVESTIGATE", "to" => "WORKTREE"}] * 2),
    {"edges" => [{"from" => "INVESTIGATE", "to" => "WORKTREE"}]},
    {"skips" => [{"node" => "VERIFY", "reason" => "Not needed"}]},
    {"skips" => [{"node" => "PLAN", "reason" => "Not needed"}]},
    {"skips" => [{"node" => "BUILD", "reason" => "Not needed"}]},
    {"skips" => [{"node" => "NOPE", "reason" => "Not needed"}]},
    {"skips" => [SKIP.merge("reason" => "")]},
    {"skips" => [SKIP.merge("reason" => "  ")]},
    {"skips" => [SKIP.merge("reason" => "two\nlines")]},
    {"skips" => [SKIP.merge("reason" => "x" * 201)]},
    {"skips" => [SKIP, SKIP]},
    PUBLISH.merge("skips" => [SKIP]),
    {"removed" => ["VERIFY"]},
    {"removed" => ["PLAN"]},
    {"removed" => ["REPRODUCE"]},
    {"removed" => ["INVESTIGATE"]},
    {"removed" => ["INVESTIGATE", "INVESTIGATE"]},
    {"removed" => ["NOPE"]},
    {"loops" => [LOOP.merge("retries" => 0)]},
    {"loops" => [LOOP.merge("retries" => -1)]},
    {"loops" => [LOOP.merge("retries" => "three")]},
    {"loops" => [LOOP.merge("retries" => 2.5)]},
    {"loops" => [LOOP.merge("retries" => nil)]},
    {"loops" => [LOOP.except("retries")]},
    {"loops" => [LOOP.merge("exit" => "")]},
    {"loops" => [LOOP.merge("exit" => "a\nb")]},
    {"loops" => [LOOP.merge("target" => "PLAN")]},
    {"loops" => [LOOP.merge("trigger" => "BUILD")]},
    {"loops" => [LOOP.merge("trigger" => "DONE")]},
    {"loops" => [LOOP.merge("trigger" => "PLAN")]},
    {"loops" => [LOOP.merge("trigger" => "NOPE")]},
    {"loops" => [LOOP.merge("trigger" => "VALIDATE")]},
    {"finish" => "VERIFY", "loops" => [LOOP.merge("trigger" => "PUBLISH")]},
    {"loops" => [LOOP, LOOP.merge("retries" => 1)]}
  ].freeze

  def ruby_graph_outcome(fixture)
    form = Giraffe::Workflows::Compiler::BASE.merge("id" => "me", "name" => "me", "scope" => "personal",
                                                    "parent" => "default", "version" => 0).merge(fixture)
    plan = Giraffe::Workflows::Compiler.new(config: @config, templates: {"me" => form}).compile("me")
    {"ok" => true, "steps" => plan["steps"], "dependencies" => plan["dependencies"], "plan" => plan, "form" => form}
  rescue Invalid => e
    {"ok" => false, "message" => e.message, "location" => e.location, "form" => form}
  end

  def test_graph_rules_in_the_editor_mirror_and_the_engine_agree
    skip "node is not installed" unless system("node", "--version", out: File::NULL, err: File::NULL)
    runner = File.expand_path("support/mirror_graph.mjs", __dir__)
    out, err, status = Open3.capture3("node", runner, stdin_data: JSON.generate("fixtures" => GRAPH_FIXTURES))
    assert status.success?, err
    mirror = JSON.parse(out)
    catalog = Giraffe::Workflows::Library.new(@config).index["catalog"]
    # The sample catalog the mirror reads must carry the same limits the server publishes.
    assert_equal catalog["optional_stages"].sort, mirror["catalog"]["optional_stages"].sort
    assert_equal catalog["required_stages"].sort, mirror["catalog"]["required_stages"].sort
    assert_equal catalog["max_edges"], mirror["catalog"]["max_edges"]
    assert_equal catalog["max_loops"], mirror["catalog"]["max_loops"]

    validation = Giraffe::Workflows::Validation.new(@config)
    GRAPH_FIXTURES.zip(mirror["results"]).each do |fixture, js|
      ruby = ruby_graph_outcome(fixture)
      label = fixture.inspect
      assert_equal ruby["ok"], js["ok"], "#{label}: ruby=#{ruby.except("plan", "form").inspect} js=#{js.inspect}"
      # The editor's check and launch's check are the same rule: what the editor accepts, launch accepts.
      assert_equal ruby["ok"], editor_accepts?(ruby["form"]), label
      if ruby["ok"]
        assert_equal ruby["steps"], js["steps"], label
        assert_equal ruby["dependencies"], js["dependencies"], label
        validation.plan!(ruby["plan"])
      else
        assert_equal ruby["message"], js["message"], label
        ruby["location"].nil? ? assert_nil(js["location"], label) : assert_equal(ruby["location"], js["location"], label)
      end
    end
    assert_includes mirror["results"].map { |r| r["ok"] }, false
    assert_includes mirror["results"].map { |r| r["ok"] }, true
  end

  def editor_accepts?(form)
    Giraffe::Workflows::Library.new(@config).validate(form)
    true
  rescue Invalid
    false
  end

  def test_a_skip_removal_or_loop_cannot_bypass_required_stages
    %w[VERIFY BUILD PUBLISH DONE].each do |id|
      refute ruby_graph_outcome("skips" => [{"node" => id, "reason" => "Not needed"}])["ok"], id
      refute ruby_graph_outcome("removed" => [id])["ok"], id
    end
    refute ruby_graph_outcome("loops" => [LOOP.merge("retries" => 0)])["ok"]
  end

  def test_orca_worker_workflow_allowlist_matches_ruby_contract_and_declarations
    skip "Node is required for worker parity test" unless system("command -v node >/dev/null 2>&1")
    worker = File.expand_path("../plugins/giraffe/worker.mjs", __dir__)
    out, err, status = Open3.capture3("node", "--input-type=module", "-e", "import { workflowSchema } from #{worker.inspect}; console.log(JSON.stringify(workflowSchema))")
    assert status.success?, "worker schema load failed: #{err}"
    schema = JSON.parse(out)
    assert_equal Giraffe::Workflows::Validation::TEMPLATE_KEYS.sort, schema.fetch("templateFields").sort
    expected_nodes = Giraffe::Workflows::Validation::FIELDS.transform_values { |keys| (Giraffe::Workflows::Validation::COMMON + keys).sort }
    assert_equal expected_nodes, schema.fetch("nodeFields").transform_values(&:sort)
    expected_settings = Giraffe::Workflows::Contract::DECLARATIONS.group_by(&:node).transform_values { |decls| decls.map(&:key).sort }
    assert_equal expected_settings, schema.fetch("stageSettings").transform_values(&:sort)
  end

  def test_default_parent_stages_are_not_marked_inherited_while_custom_parent_stages_are
    skip "Node is required for origins parity test" unless system("command -v node >/dev/null 2>&1")
    direct = Giraffe::Workflows::Compiler::BASE.merge("id" => "direct", "name" => "Direct copy", "scope" => "project",
                                                      "parent" => "default", "version" => 0)
    grandchild = Giraffe::Workflows::Compiler::BASE.merge("id" => "child", "name" => "Team child", "scope" => "personal",
                                                          "parent" => "direct", "version" => 0)
    compiler = Giraffe::Workflows::Compiler.new(config: @config, templates: {"direct" => direct, "child" => grandchild})
    direct_plan = compiler.compile("direct")
    child_plan = compiler.compile("child")

    assert_empty direct_plan.dig("origins", "steps")
    assert_equal "inherited", child_plan.dig("origins", "steps", "REPRODUCE")
    assert_equal "inherited", child_plan.dig("origins", "steps", "INVESTIGATE")

    studio = File.expand_path("../plugins/giraffe/panel/studio-model.mjs", __dir__)
    script = <<~JS
      import { layout, sampleLibrary, saveSample } from #{studio.inspect};
      let lib = sampleLibrary();
      const direct = { id: 'direct', name: 'Direct copy', scope: 'project', parent: 'default', version: 0, finish: 'DONE', nodes: [], settings: {} };
      const directPlan = layout(lib, direct);
      lib = saveSample(lib, direct);
      const child = { id: 'child', name: 'Team child', scope: 'personal', parent: 'direct', version: 0, finish: 'DONE', nodes: [], settings: {} };
      const childPlan = layout(lib, child);
      console.log(JSON.stringify({ direct: directPlan.origins.steps, child: childPlan.origins.steps }));
    JS
    out, err, status = Open3.capture3("node", "--input-type=module", "-e", script)
    assert status.success?, "studio origins parity check failed: #{err}"
    js = JSON.parse(out)
    assert_equal "own", js.dig("direct", "REPRODUCE")
    assert_equal "own", js.dig("direct", "INVESTIGATE")
    assert_equal "inherited", js.dig("child", "REPRODUCE")
    assert_equal "inherited", js.dig("child", "INVESTIGATE")
  end
end
