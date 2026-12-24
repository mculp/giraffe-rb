# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/workflow_mirror_fixtures"

# Settings merge parity between the Ruby compiler and the JS panel mirror, plus allowlist and origins parity.
class WorkflowMirrorSettingsParityTest < Minitest::Test
  include WorkflowMirrorFixtures::Setup
  Invalid = WorkflowMirrorFixtures::Invalid

  def test_ruby_compiler_and_js_mirror_agree_on_identical_fixtures
    require_node!
    cases = resolved_fixtures
    mirror = run_compile_mirror(cases)
    cases.zip(mirror).each { |fixture, js| assert_settings_match(fixture, js: js) }
    assert_equal [true, true], [mirror.map { |r| r["ok"] }.include?(false), mirror.map { |r| r["ok"] }.include?(true)]
  end

  def test_orca_worker_workflow_allowlist_matches_ruby_contract_and_declarations
    require_node!("Node is required for worker parity test")
    schema = load_worker_schema
    assert_equal Giraffe::Workflows::Validation::TEMPLATE_KEYS.sort, schema.fetch("templateFields").sort
    assert_equal expected_node_fields, schema.fetch("nodeFields").transform_values(&:sort)
    assert_equal expected_stage_settings, schema.fetch("stageSettings").transform_values(&:sort)
  end

  def test_default_parent_stages_are_not_marked_inherited_while_custom_parent_stages_are
    require_node!("Node is required for origins parity test")
    assert_ruby_origins
    assert_studio_origins
  end

  private

  def resolved_fixtures
    models = Giraffe::Workflows::Contract.models(config)
    subs = {model: models.first, other: models.find { |name| name != models.first } || models.first, budget: config["call_budget_usd"].to_f}
    WorkflowMirrorFixtures::SETTINGS_FIXTURES.map { |f| {node: f[:node], parent: substitute(f[:parent], subs: subs), own: substitute(f[:own], subs: subs)} }
  end

  def substitute(options, subs:)
    options.transform_values { |val| val == "@model" ? subs[:model] : val == "@other_model" ? subs[:other] : val.is_a?(Float) ? (val * subs[:budget]).round(4) : val }
  end

  def run_compile_mirror(cases)
    input = JSON.generate("declarations" => Giraffe::Workflows::Contract.catalog(config)["declarations"], "fixtures" => cases)
    out, err, status = Open3.capture3("node", WorkflowMirrorFixtures::COMPILE_RUNNER, stdin_data: input)
    assert status.success?, err
    JSON.parse(out)
  end

  def ruby_outcome(fixture)
    templates = {"proj" => template_form("proj", scope: "project", parent: "default", settings: setting_map(fixture[:node], values: fixture[:parent])),
                 "me" => template_form("me", scope: "personal", parent: "proj", settings: setting_map(fixture[:node], values: fixture[:own]))}
    {"ok" => true, "settings" => Giraffe::Workflows::Compiler.new(config: config, templates: templates).compile("me").dig("settings", fixture[:node])}
  rescue Invalid => error
    {"ok" => false, "message" => error.message}
  end

  def setting_map(node, values:) = values.empty? ? {} : {node => values}

  def template_form(id, scope:, parent:, settings:)
    Giraffe::Workflows::Compiler::BASE.merge("id" => id, "name" => id, "scope" => scope, "parent" => parent, "version" => 0, "settings" => settings)
  end

  def assert_settings_match(fixture, js:)
    ruby = ruby_outcome(fixture)
    assert_equal ruby["ok"], js["ok"], "#{fixture.inspect}: ruby=#{ruby.inspect} js=#{js.inspect}"
    return assert_equal(ruby["settings"], js["settings"], fixture.inspect) if ruby["ok"]
    assert_equal ruby["message"], js["message"], fixture.inspect if ruby["message"].include?("cannot be weakened")
  end

  def load_worker_schema
    worker = File.expand_path("../plugins/giraffe/worker.mjs", __dir__)
    out, err, status = Open3.capture3("node", "--input-type=module", "-e", "import { workflowSchema } from #{worker.inspect}; console.log(JSON.stringify(workflowSchema))")
    assert status.success?, "worker schema load failed: #{err}"
    JSON.parse(out)
  end

  def expected_node_fields = Giraffe::Workflows::NodeTypes.all.to_h { |type| [type.kind, (Giraffe::Workflows::Validation::COMMON + type.fields).sort] }
  def expected_stage_settings = Giraffe::Workflows::Contract::DECLARATIONS.group_by(&:node).transform_values { |decls| decls.map(&:key).sort }

  def assert_ruby_origins
    direct = template_form("direct", scope: "project", parent: "default", settings: {}).merge("name" => "Direct copy")
    child = template_form("child", scope: "personal", parent: "direct", settings: {}).merge("name" => "Team child")
    compiler = Giraffe::Workflows::Compiler.new(config: config, templates: {"direct" => direct, "child" => child})
    assert_empty compiler.compile("direct").dig("origins", "steps")
    assert_equal %w[inherited inherited], [compiler.compile("child").dig("origins", "steps", "REPRODUCE"), compiler.compile("child").dig("origins", "steps", "INVESTIGATE")]
  end

  def assert_studio_origins
    out, err, status = Open3.capture3("node", "--input-type=module", "-e", studio_origins_script)
    assert status.success?, "studio origins parity check failed: #{err}"
    js = JSON.parse(out)
    assert_equal %w[own own], [js.dig("direct", "REPRODUCE"), js.dig("direct", "INVESTIGATE")]
    assert_equal %w[inherited inherited], [js.dig("child", "REPRODUCE"), js.dig("child", "INVESTIGATE")]
  end

  def studio_origins_script
    studio = File.expand_path("../plugins/giraffe/panel/studio-model.mjs", __dir__)
    ["import { layout, sampleLibrary, saveSample } from #{studio.inspect}; let lib = sampleLibrary();",
     "const direct = { id: 'direct', name: 'Direct copy', scope: 'project', parent: 'default', version: 0, finish: 'DONE', nodes: [], settings: {} }; const directPlan = layout(lib, direct); lib = saveSample(lib, direct);",
     "const child = { id: 'child', name: 'Team child', scope: 'personal', parent: 'direct', version: 0, finish: 'DONE', nodes: [], settings: {} };",
     "console.log(JSON.stringify({ direct: directPlan.origins.steps, child: layout(lib, child).origins.steps }));"].join("\n")
  end
end

# Graph rule parity between the editor mirror, Ruby compiler, Library#validate, and launch Validation#plan!.
class WorkflowMirrorGraphParityTest < Minitest::Test
  include WorkflowMirrorFixtures::Setup
  Invalid = WorkflowMirrorFixtures::Invalid

  def test_graph_rules_in_the_editor_mirror_and_the_engine_agree
    require_node!
    mirror = run_graph_mirror
    assert_catalog_limits_match(mirror)
    WorkflowMirrorFixtures::GRAPH_FIXTURES.zip(mirror["results"]).each { |fixture, js| assert_graph_match(fixture, js: js, validation: Giraffe::Workflows::Validation.new(config)) }
    assert_equal [true, true], [mirror["results"].map { |r| r["ok"] }.include?(false), mirror["results"].map { |r| r["ok"] }.include?(true)]
  end

  def test_any_stage_but_the_ending_can_be_removed_or_skipped
    outcomes = %w[VERIFY BUILD PUBLISH DONE].to_h do |id|
      [id, [ruby_graph_outcome("removed" => [id])["ok"], ruby_graph_outcome("skips" => [{"node" => id, "reason" => "Not needed"}])["ok"]]]
    end
    assert_equal({"VERIFY" => [true, true], "BUILD" => [true, true], "PUBLISH" => [true, true], "DONE" => [false, false]}, outcomes)
    refute ruby_graph_outcome("loops" => [WorkflowMirrorFixtures::LOOP.merge("retries" => 0)])["ok"]
  end

  private

  def run_graph_mirror
    out, err, status = Open3.capture3("node", WorkflowMirrorFixtures::GRAPH_RUNNER, stdin_data: JSON.generate("fixtures" => WorkflowMirrorFixtures::GRAPH_FIXTURES))
    assert status.success?, err
    JSON.parse(out)
  end

  def assert_catalog_limits_match(mirror)
    catalog = Giraffe::Workflows::Library.new(config).index["catalog"]
    assert_equal catalog["optional_stages"].sort, mirror["catalog"]["optional_stages"].sort
    passing = ->(reqs) { reqs.select { |req| req["pass_required"] }.sort_by { |req| [req["stage"], req["family"]] } }
    assert_equal passing.(catalog["requirements"]), passing.(mirror["catalog"]["requirements"])
    assert_equal catalog.values_at("max_edges", "max_loops", "default_skips"), mirror["catalog"].values_at("max_edges", "max_loops", "default_skips")
  end

  def assert_graph_match(fixture, js:, validation:)
    ruby = ruby_graph_outcome(fixture)
    assert_equal [ruby["ok"], ruby["ok"]], [js["ok"], editor_accepts?(ruby["form"])], "#{fixture.inspect}: ruby=#{ruby.except("plan", "form").inspect} js=#{js.inspect}"
    return assert_graph_ok(ruby, js: js, validation: validation, label: fixture.inspect) if ruby["ok"]
    assert_graph_refusal(ruby, js: js, label: fixture.inspect)
  end

  def assert_graph_ok(ruby, js:, validation:, label:)
    assert_equal ruby.values_at("steps", "dependencies", "skips"), js.values_at("steps", "dependencies", "skips"), label
    validation.plan!(ruby["plan"])
  end

  def assert_graph_refusal(ruby, js:, label:)
    assert_equal ruby["message"], js["message"], label
    ruby["location"].nil? ? assert_nil(js["location"], label) : assert_equal(ruby["location"], js["location"], label)
  end

  def ruby_graph_outcome(fixture)
    form = Giraffe::Workflows::Compiler::BASE.merge("id" => "me", "name" => "me", "scope" => "personal", "parent" => "default", "version" => 0).merge(fixture)
    plan = Giraffe::Workflows::Compiler.new(config: config, templates: {"me" => form}).compile("me")
    {"ok" => true, "steps" => plan["steps"], "dependencies" => plan["dependencies"], "skips" => plan.fetch("skips", []), "plan" => plan, "form" => form}
  rescue Invalid => error
    {"ok" => false, "message" => error.message, "location" => error.location, "form" => form}
  end

  def editor_accepts?(form)
    Giraffe::Workflows::Library.new(config).validate(form)
    true
  rescue Invalid
    false
  end
end
