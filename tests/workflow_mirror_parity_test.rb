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
    plan = Giraffe::Workflows::Compiler.new(@config, templates).compile("me")
    {"ok" => true, "settings" => plan.dig("settings", fixture[:node])}
  rescue Invalid => e
    {"ok" => false, "message" => e.message}
  end

  def test_ruby_compiler_and_js_mirror_agree_on_identical_fixtures
    skip "the Orca panel is not part of the core gem" unless File.file?(File.expand_path("../plugins/giraffe/panel/studio-model.mjs", __dir__))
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
end
