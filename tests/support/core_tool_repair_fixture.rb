# frozen_string_literal: true

module CoreToolRepairFixture
  private attr_reader :root

  BUILD = File.expand_path("../../evals/fixtures/build_fixture.sh", __dir__)
  CLAUSES = %w[outcome:baseline constraint:clean].freeze
  TICKET = {"id" => "ACME-109", "title" => "Keep quality baseline", "description" => "Keep baseline green."}.freeze

  def setup
    @root = Dir.mktmpdir("giraffe-tool-repair-")
  end

  def teardown = FileUtils.remove_entry(root)

  private

  def fixture_repo
    repo = File.join(root, "repo")
    origin = File.join(root, "origin.git")
    assert system("bash", BUILD, "tool-sandi", repo, out: File::NULL, err: File::NULL), "fixture failed"
    initialize_fixture_origin(origin: origin, repo: repo)
    repo
  end

  def initialize_fixture_origin(origin:, repo:)
    git = Giraffe::Git.new
    Giraffe::Command.new.run!(["git", "init", "--bare", origin], cwd: root)
    git.call(repo, "remote", "add", "origin", origin)
    git.call(repo, "push", "-u", "origin", "HEAD:refs/heads/main")
  end

  def config_for(repo, tools:, nodes:, finish: "VERIFY")
    workflow = {"name" => "Tool gate", "finish" => finish, "nodes" => nodes}
    settings = repo_settings(repo).merge("workflow_tools" => tools, "workflow" => workflow)
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(settings))
  end

  def repo_settings(repo)
    {"store" => "local", "repo" => repo, "runs_dir" => File.join(root, "runs"),
     "github_repo" => "example/app", "base" => "HEAD", "pr_base" => "main", "runner" => "scripted",
     "sandbox_checks" => false, "checks" => [[RbConfig.ruby, "-e", "exit 0"]],
     "spec_command" => [RbConfig.ruby, "{spec}"]}
  end

  TRIAGE = {"questions" => [], "summary" => "Keep baseline", "ui" => false, "bug" => false, "outcome_register" => {
    "why" => "Baseline stays green.", "actors" => [{"id" => "actor:dev", "situation" => "Running Sandi."}],
    "positive_postconditions" => [{"id" => CLAUSES[0], "statement" => "Baseline passes."}],
    "negative_face" => [{"id" => CLAUSES[1], "statement" => "No regressions."}], "declared_gaps" => []
  }}.freeze
  IMPLEMENTATION_PLAN = {"steps" => [{"id" => "s1", "classification" => "CONFORM", "intent" => "Update report",
                                     "outcome_ids" => CLAUSES, "evidence" => [{"role" => "existing_pattern", "kind" => "codebase", "ref" => "lib/acme/report.rb:1", "claim" => "Report class"}]}]}.freeze

  def run_harness(run, builds:)
    Giraffe::Harness.new(run, runner: Giraffe::Runners::Scripted.new(script(builds))).run
  end

  def start_sandi_gate_run
    Giraffe::Run.start(config_for(fixture_repo, tools: SANDI_TOOLS, nodes: [SANDI_NODE]), ticket: TICKET)
  end

  SANDI_TOOLS = {"Sandi" => {"version" => "1.0.0", "role" => "check", "argv" => [RbConfig.ruby, ".tools/sandi.rb", "--report"],
                            "inputs" => [], "outputs" => %w[pass counts regressed excerpt],
                            "capabilities" => {"network" => false, "writes" => false},
                            "limits" => {"timeout_seconds" => 60, "max_output_bytes" => 20_000}}}.freeze
  SANDI_NODE = {"id" => "w-sandi", "name" => "Sandi", "kind" => "tool", "tool" => "Sandi", "inputs" => {}, "after" => [], "before" => "VERIFY"}.freeze

  def sandi_repair_builds
    [report_build("First draft", title: "x" * 90), report_build("Fixed line length", title: "ok")]
  end

  def report_build(summary, title:)
    {"output" => {"questions" => [], "summary" => summary},
     "writes" => {"lib/acme/report.rb" => "module Acme\n  class Report\n    def title = #{title.inspect}\n  end\nend\n"}}
  end

  def script(builds)
    {"triage" => [TRIAGE], "investigate" => Array.new(3) { investigation },
     "plan" => [plan], "build" => builds, "review" => Array.new(builds.size) { review }, "audit" => [audit]}
  end

  def investigation = {"questions" => [], "summary" => "Report is in lib/acme/report.rb", "findings" => []}
  def review = {"questions" => [], "summary" => "Looks good", "findings" => []}

  def plan
    coverage = CLAUSES.map { |id| {"outcome_id" => id, "status" => "planned", "planned_node" => "VERIFY", "strategy" => "Run checks"} }
    {"questions" => [], "ui" => false, "implementation_plan" => IMPLEMENTATION_PLAN, "test_plan" => {"coverage" => coverage}}
  end

  def audit
    clauses = CLAUSES.map { |id| {"clause_id" => id, "verdict" => "met", "evidence" => [{"ref" => "lib/acme/report.rb:1", "note" => "Checks pass"}]} }
    {"questions" => [], "clauses" => clauses, "missed" => [], "screens" => []}
  end
end
