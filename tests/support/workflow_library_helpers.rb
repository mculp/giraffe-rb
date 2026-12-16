# frozen_string_literal: true

require "fileutils"
require "json"
require "tmpdir"
require_relative "../../lib/giraffe/control"

module WorkflowLibraryFixtures
  Invalid = Giraffe::Workflows::Invalid
  Conflict = Giraffe::Workflows::Conflict

  def setup
    @dir = Dir.mktmpdir("giraffe workflow ")
    @config = Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => dir, "runs_dir" => File.join(dir, "runs"), "github_repo" => "example/app",
      "checks" => [["true"]], "spec_command" => ["ruby", "{spec}"], "workflow_checks" => {"Lint" => ["private-binary"]}, "workflow_models" => ["haiku"]))
    @lib = Giraffe::Workflows::Library.new(config)
  end

  def teardown = FileUtils.remove_entry(dir)

  private

  attr_reader :dir, :config, :lib

  def named(id, **attrs)
    {"id" => id, "name" => "Approval #{id}", "kind" => "approval", "after" => [], "before" => "PUBLISH", "prompt" => "Do we have sign-off?"}.merge(attrs.transform_keys(&:to_s))
  end

  def form(**changes)
    Giraffe::Workflows::Compiler::BASE.merge("id" => "local", "scope" => "personal", "version" => 0, "name" => "My flow").merge(changes.transform_keys(&:to_s))
  end

  def save(template) = lib.save(template, expected: lib.index["revision"])
  def invalid(**fields) = assert_raises(Invalid) { lib.validate(form(**fields)) }
  def compiled(**changes) = lib.validate(form(**changes))
  def repair_loop(**over) = {"trigger" => "VERIFY", "target" => "BUILD", "exit" => "checks_pass", "retries" => 2}.merge(over)

  def tool(**changes)
    {"version" => "1.0", "argv" => ["selector", "--json"], "inputs" => ["candidate"], "outputs" => ["tests"],
     "capabilities" => {"network" => false, "writes" => false}, "limits" => {"timeout_seconds" => 30, "max_output_bytes" => 10_000}}.merge(changes.transform_keys(&:to_s))
  end

  def tool_lib
    data = config.data.merge("workflow_tools" => {"Selector" => tool(outputs: ["tests"], inputs: ["candidate"]), "Runner" => tool(inputs: ["tests"], outputs: ["report"])})
    Giraffe::Workflows::Library.new(Giraffe::Config.new(data))
  end

  def tool_node(id, label:, inputs: {}, **attrs)
    {"id" => id, "name" => "Tool #{id}", "kind" => "tool", "tool" => label, "inputs" => inputs, "after" => [], "before" => "VERIFY"}.merge(attrs.transform_keys(&:to_s))
  end

  def chain_rows
    base = lib.validate(form).except("preview")
    grown = lib.validate(form(nodes: [named("w-gate")])).except("preview").merge("base_digest" => base["digest"])
    marker = {"id" => 2, "parent_revision_id" => 1, "actor" => "operator", "request_id" => "req-1", "insertion_point" => {"before" => "PUBLISH", "node_id" => "w-gate"}, "run_id" => "r1"}
    [[chain_row(1, plan: base), chain_row(2, plan: base), chain_row(3, plan: grown, extra: {"workflow_revision" => marker}), chain_row(4, plan: grown)], marker, base, grown]
  end

  def chain_row(rev, plan:, extra: {})
    {"version" => 1, "run_id" => "r1", "revision" => rev, "config" => {"workflow_snapshot" => plan}}.merge(extra)
  end
end
