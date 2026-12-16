# frozen_string_literal: true

require "fileutils"
require "json"
require "rbconfig"
require "tmpdir"
require_relative "../../lib/giraffe/harness"
require_relative "../../lib/giraffe/runners/scripted"
require_relative "../../lib/giraffe/graph_view"

module WorkflowRepairFixtures
  BUILD = File.expand_path("../../evals/fixtures/build_fixture.sh", __dir__)
  CLAUSES = %w[outcome:baseline constraint:clean].freeze
  TICKET = {"id" => "ACME-109", "title" => "Keep quality baseline", "description" => "Keep baseline green."}.freeze
  DEFAULT_LOOP = {"trigger" => "VERIFY", "target" => "BUILD", "exit" => "checks_pass", "retries" => 2}.freeze

  def setup = (@root = Dir.mktmpdir("giraffe-workflow-repair-"))
  def teardown = FileUtils.remove_entry(root)

  private

  attr_reader :root, :retries, :loop_override, :extra_workflow

  def fixture_repo
    repo, origin = File.join(root, "repo"), File.join(root, "origin.git")
    assert system("bash", BUILD, "tool-sandi", repo, out: File::NULL, err: File::NULL), "fixture failed"
    Giraffe::Command.new.run!(["git", "init", "--bare", origin], cwd: root)
    push_origin(repo, origin: origin)
    repo
  end

  def push_origin(repo, origin:)
    git = Giraffe::Git.new
    git.call(repo, "remote", "add", "origin", origin)
    git.call(repo, "push", "-u", "origin", "HEAD:refs/heads/main")
  end

  def sandi_tools
    {"Sandi" => {"version" => "1.0.0", "role" => "check", "argv" => [RbConfig.ruby, ".tools/sandi.rb", "--report"],
                 "inputs" => [], "outputs" => %w[pass counts regressed excerpt],
                 "capabilities" => {"network" => false, "writes" => false}, "limits" => {"timeout_seconds" => 60, "max_output_bytes" => 20_000}}}
  end

  def sandi_node
    {"id" => "w-sandi", "name" => "Sandi", "kind" => "tool", "tool" => "Sandi", "inputs" => {}, "after" => [], "before" => "VERIFY"}
  end

  def config_for(repo, tools:, nodes:)
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => repo, "runs_dir" => File.join(root, "runs"), "github_repo" => "example/app",
      "base" => "HEAD", "pr_base" => "main", "runner" => "scripted", "sandbox_checks" => false,
      "checks" => [[RbConfig.ruby, "-e", "exit 0"]], "spec_command" => [RbConfig.ruby, "{spec}"],
      "workflow_tools" => tools, "workflow" => workflow_spec(nodes)))
  end

  def workflow_spec(nodes)
    active_loop = loop_override || DEFAULT_LOOP.merge("retries" => retries || DEFAULT_LOOP["retries"])
    {"name" => "Tool gate", "finish" => "VERIFY", "nodes" => nodes, "loops" => [active_loop]}.merge(extra_workflow || {})
  end

  def report_build(summary:, body:)
    {"output" => {"questions" => [], "summary" => summary}, "writes" => {"lib/acme/report.rb" => "module Acme\n  class Report\n    def title = \"#{body}\"\n  end\nend\n"}}
  end

  def run_harness_stopping(subject, builds:)
    Giraffe::Harness.new(subject, runner: Giraffe::Runners::Scripted.new(script(builds))).run
  rescue Giraffe::Error, PrGraph::ContractError => error
    {"status" => "stopped", "error" => error.message}
  end

  def script(builds)
    {"triage" => [triage_payload], "investigate" => Array.new(3) { {"questions" => [], "summary" => "Report is in lib/acme/report.rb", "findings" => []} },
     "plan" => [plan_payload], "build" => builds, "review" => Array.new(builds.size) { {"questions" => [], "summary" => "Looks good", "findings" => []} },
     "audit" => [audit_payload]}
  end

  def triage_payload
    {"questions" => [], "summary" => "Keep baseline", "ui" => false, "bug" => false, "outcome_register" => {
      "why" => "Baseline stays green.", "actors" => [{"id" => "actor:dev", "situation" => "Running Sandi."}],
      "positive_postconditions" => [{"id" => CLAUSES[0], "statement" => "Baseline passes."}],
      "negative_face" => [{"id" => CLAUSES[1], "statement" => "No regressions."}], "declared_gaps" => []}}
  end

  def plan_payload
    {"questions" => [], "ui" => false,
     "implementation_plan" => {"steps" => [{"id" => "s1", "classification" => "CONFORM", "intent" => "Update report", "outcome_ids" => CLAUSES,
                                            "evidence" => [{"role" => "existing_pattern", "kind" => "codebase", "ref" => "lib/acme/report.rb:1", "claim" => "Report class"}]}]},
     "test_plan" => {"coverage" => CLAUSES.map { |id| {"outcome_id" => id, "status" => "planned", "planned_node" => "VERIFY", "strategy" => "Run checks"} }}}
  end

  def audit_payload
    {"questions" => [], "clauses" => CLAUSES.map { |id| {"clause_id" => id, "verdict" => "met", "evidence" => [{"ref" => "lib/acme/report.rb:1", "note" => "Checks pass"}]} },
     "missed" => [], "screens" => []}
  end
end
