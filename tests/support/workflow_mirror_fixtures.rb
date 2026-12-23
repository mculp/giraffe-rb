# frozen_string_literal: true

require "json"
require "open3"
require "tmpdir"
require_relative "../../lib/giraffe/control"

module WorkflowMirrorFixtures
  Invalid = Giraffe::Workflows::Invalid
  COMPILE_RUNNER = File.expand_path("mirror_compile.mjs", __dir__)
  GRAPH_RUNNER = File.expand_path("mirror_graph.mjs", __dir__)

  SETTINGS_FIXTURES = [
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

  JOINS = [{"from" => "VALIDATE", "to" => "DONE"}, {"from" => "REVIEW-APP", "to" => "DONE"}].freeze
  LOOP = {"trigger" => "VERIFY", "target" => "BUILD", "exit" => "checks_pass", "retries" => 2}.freeze
  SKIP = {"node" => "REVIEW-APP", "reason" => "No UI in this change"}.freeze
  PUBLISH = {"finish" => "PUBLISH"}.freeze

  NOTES = {"id" => "w-notes", "kind" => "custom", "name" => "Notes", "before" => "INVESTIGATE", "after" => [], "prompt" => "Read first."}.freeze
  # Every way a workflow asks for INVESTIGATE, declines it or drops it, and one that says nothing about it.
  RESEARCH_FIXTURES = [
    *[{"enabled" => true}, {"prompt" => "Look at the queue."}, {"model" => "haiku"}, {"budget" => 1.0}, {"enabled" => false},
      {"enabled" => false, "prompt" => "Look at the queue."}, {}].map { |options| {"settings" => {"INVESTIGATE" => options}} },
    {"nodes" => [NOTES]}, {"nodes" => [NOTES.merge("before" => "PLAN")]}, {"nodes" => [NOTES], "settings" => {"INVESTIGATE" => {"enabled" => false}}},
    {"nodes" => [NOTES], "skips" => [{"node" => "INVESTIGATE", "reason" => "Known area"}]},
    {"settings" => {"PLAN" => {"prompt" => "Be brief."}}},
    {"skips" => [{"node" => "INVESTIGATE", "reason" => "PLAN researches the repository itself"}], "settings" => {"INVESTIGATE" => {"enabled" => true}}}
  ].freeze

  GRAPH_FIXTURES = [
    *RESEARCH_FIXTURES,
    {}, PUBLISH.merge("edges" => [{"from" => "INVESTIGATE", "to" => "WORKTREE"}]),
    PUBLISH.merge("edges" => [{"from" => "VERIFY", "to" => "PUBLISH"}, {"from" => "REPRODUCE", "to" => "PUBLISH"}]),
    {"edges" => [{"from" => "VERIFY", "to" => "DESC-SYNC"}] + JOINS}, {"skips" => [SKIP]},
    {"skips" => [{"node" => "INVESTIGATE", "reason" => "Known area"}, SKIP]}, {"loops" => [LOOP]},
    {"loops" => [LOOP.merge("trigger" => "CI-WATCH", "retries" => 5)]}, PUBLISH.merge("loops" => [LOOP]),
    {"finish" => "VERIFY", "loops" => [LOOP]}, {"loops" => [LOOP], "skips" => [SKIP]},
    PUBLISH.merge("edges" => [{"from" => "BUILD", "to" => "BUILD"}]), PUBLISH.merge("edges" => [{"from" => "BUILD", "to" => "PLAN"}]),
    PUBLISH.merge("edges" => [{"from" => "NOPE", "to" => "PLAN"}]), PUBLISH.merge("edges" => [{"from" => "PLAN", "to" => "NOPE"}]),
    PUBLISH.merge("edges" => [{"from" => "INVESTIGATE", "to" => "WORKTREE"}] * 2), {"edges" => [{"from" => "INVESTIGATE", "to" => "WORKTREE"}]},
    {"skips" => [{"node" => "VERIFY", "reason" => "Not needed"}]}, {"skips" => [{"node" => "PLAN", "reason" => "Not needed"}]},
    {"skips" => [{"node" => "BUILD", "reason" => "Not needed"}]}, {"skips" => [{"node" => "NOPE", "reason" => "Not needed"}]},
    {"skips" => [SKIP.merge("reason" => "")]}, {"skips" => [SKIP.merge("reason" => "  ")]},
    {"skips" => [SKIP.merge("reason" => "two\nlines")]}, {"skips" => [SKIP.merge("reason" => "x" * 201)]},
    {"skips" => [SKIP, SKIP]}, PUBLISH.merge("skips" => [SKIP]), {"removed" => ["VERIFY"]}, {"removed" => ["PLAN"]},
    {"removed" => ["REPRODUCE"]}, {"removed" => ["INVESTIGATE"]}, {"removed" => ["INVESTIGATE", "INVESTIGATE"]},
    {"removed" => ["NOPE"]}, {"loops" => [LOOP.merge("retries" => 0)]}, {"loops" => [LOOP.merge("retries" => -1)]},
    {"loops" => [LOOP.merge("retries" => "three")]}, {"loops" => [LOOP.merge("retries" => 2.5)]},
    {"loops" => [LOOP.merge("retries" => nil)]}, {"loops" => [LOOP.except("retries")]}, {"loops" => [LOOP.merge("exit" => "")]},
    {"loops" => [LOOP.merge("exit" => "a\nb")]}, {"loops" => [LOOP.merge("target" => "PLAN")]}, {"loops" => [LOOP.merge("trigger" => "BUILD")]},
    {"loops" => [LOOP.merge("trigger" => "DONE")]}, {"loops" => [LOOP.merge("trigger" => "PLAN")]},
    {"loops" => [LOOP.merge("trigger" => "NOPE")]}, {"loops" => [LOOP.merge("trigger" => "VALIDATE")]},
    {"finish" => "VERIFY", "loops" => [LOOP.merge("trigger" => "PUBLISH")]}, {"loops" => [LOOP, LOOP.merge("retries" => 1)]}
  ].freeze

  module Setup
    def setup
      @dir = Dir.mktmpdir("giraffe parity ")
      @config = Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
        "store" => "local", "repo" => dir, "runs_dir" => File.join(dir, "runs"), "github_repo" => "example/app",
        "checks" => [["true"]], "spec_command" => ["ruby", "{spec}"], "workflow_models" => ["haiku"]))
    end

    def teardown = FileUtils.remove_entry(dir)

    private

    attr_reader :dir, :config

    def require_node!(reason = "node is not installed")
      skip reason unless system("node", "--version", out: File::NULL, err: File::NULL)
    end
  end
end
