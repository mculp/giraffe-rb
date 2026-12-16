# frozen_string_literal: true

require "fileutils"
require "json"
require "minitest/autorun"
require "rbconfig"
require "tmpdir"
require_relative "../lib/giraffe/harness"
require_relative "../lib/giraffe/runners/scripted"

# Exercises real Harness + Schedule + Coordinator + LocalStore flows for:
# 1. Sandi blocking before VERIFY -> coordinator VERIFY->BUILD repair -> fresh build_manifest -> Sandi passes -> VERIFY passes.
# 2. Large (>1.1 MB) tool outputs offloading to tool_outputs/ so .state.jsonl never overflows, while linked tools read them.
class ToolGateRepairTest < Minitest::Test
  BUILD = File.expand_path("../evals/fixtures/build_fixture.sh", __dir__)
  CLAUSES = %w[outcome:baseline constraint:clean].freeze
  TICKET = {"id" => "ACME-109", "title" => "Keep quality baseline", "description" => "Keep baseline green."}.freeze

  def setup
    @root = Dir.mktmpdir("giraffe-tool-repair-")
  end

  def teardown = FileUtils.remove_entry(@root)

  def fixture_repo
    repo = File.join(@root, "repo")
    origin = File.join(@root, "origin.git")
    assert system("bash", BUILD, "tool-sandi", repo, out: File::NULL, err: File::NULL), "fixture failed"
    git = Giraffe::Git.new
    Giraffe::Command.new.run!(["git", "init", "--bare", origin], cwd: @root)
    git.call(repo, "remote", "add", "origin", origin)
    git.call(repo, "push", "-u", "origin", "HEAD:refs/heads/main")
    repo
  end

  def config_for(repo, tools:, nodes:)
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => repo, "runs_dir" => File.join(@root, "runs"),
      "github_repo" => "example/app", "base" => "HEAD", "pr_base" => "main", "runner" => "scripted",
      "sandbox_checks" => false, "checks" => [[RbConfig.ruby, "-e", "exit 0"]],
      "spec_command" => [RbConfig.ruby, "{spec}"], "workflow_tools" => tools,
      "workflow" => {"name" => "Tool gate", "finish" => "VERIFY", "nodes" => nodes}
    ))
  end

  def script(builds)
    {"triage" => [{"questions" => [], "summary" => "Keep baseline", "ui" => false, "bug" => false, "outcome_register" => {
       "why" => "Baseline stays green.", "actors" => [{"id" => "actor:dev", "situation" => "Running Sandi."}],
       "positive_postconditions" => [{"id" => CLAUSES[0], "statement" => "Baseline passes."}],
       "negative_face" => [{"id" => CLAUSES[1], "statement" => "No regressions."}], "declared_gaps" => []}}],
     "investigate" => Array.new(3) { {"questions" => [], "summary" => "Report is in lib/acme/report.rb", "findings" => []} },
     "plan" => [{"questions" => [], "ui" => false,
                 "implementation_plan" => {"steps" => [{"id" => "s1", "classification" => "CONFORM", "intent" => "Update report",
                                                        "outcome_ids" => CLAUSES, "evidence" => [{"role" => "existing_pattern", "kind" => "codebase", "ref" => "lib/acme/report.rb:1", "claim" => "Report class"}]}]},
                 "test_plan" => {"coverage" => CLAUSES.map { |id| {"outcome_id" => id, "status" => "planned", "planned_node" => "VERIFY", "strategy" => "Run checks"} }}}],
     "build" => builds,
     "review" => Array.new(builds.size) { {"questions" => [], "summary" => "Looks good", "findings" => []} },
     "audit" => [{"questions" => [], "clauses" => CLAUSES.map { |id| {"clause_id" => id, "verdict" => "met", "evidence" => [{"ref" => "lib/acme/report.rb:1", "note" => "Checks pass"}]} }, "missed" => [], "screens" => []}]}
  end

  def test_sandi_gate_failure_routes_through_harness_repair_and_passes_verify
    repo = fixture_repo
    tools = {"Sandi" => {"version" => "1.0.0", "role" => "check", "argv" => [RbConfig.ruby, ".tools/sandi.rb", "--report"],
                         "inputs" => [], "outputs" => %w[pass counts regressed excerpt],
                         "capabilities" => {"network" => false, "writes" => false},
                         "limits" => {"timeout_seconds" => 60, "max_output_bytes" => 20_000}}}
    sandi = {"id" => "w-sandi", "name" => "Sandi", "kind" => "tool", "tool" => "Sandi", "inputs" => {}, "after" => [], "before" => "VERIFY"}
    run = Giraffe::Run.start(config_for(repo, tools: tools, nodes: [sandi]), ticket: TICKET)
    builds = [
      {"output" => {"questions" => [], "summary" => "First draft"}, "writes" => {"lib/acme/report.rb" => "module Acme\n  class Report\n    def title = \"#{'x' * 90}\"\n  end\nend\n"}},
      {"output" => {"questions" => [], "summary" => "Fixed line length"}, "writes" => {"lib/acme/report.rb" => "module Acme\n  class Report\n    def title = \"ok\"\n  end\nend\n"}}
    ]

    state = Giraffe::Harness.new(run, runner: Giraffe::Runners::Scripted.new(script(builds))).run
    assert_equal "verified", state["status"]
    rec = state.dig("runtime", "workflow_progress", "w-sandi")
    assert_equal "completed", rec["status"]
    assert_equal 2, rec["iteration"]
    assert_equal ["failed"], rec["history"].map { |row| row["status"] }
    assert_nil rec["history"].first["evidence"]
    refute_equal rec["history"].first["candidate_sha"], rec["candidate_sha"]
    edges = run.coordinator.snapshot.fetch("edges")
    assert edges.any? { |e| e["from"] == "w-sandi" && e["to"] == "BUILD" && e["reason"].include?("tool_blocked: Sandi failed") }
    refute edges.any? { |e| e["from"] == "VERIFY" && e["to"] == "BUILD" }, "native tool-node repair must not emit a synthetic VERIFY edge"
  end

  def test_large_tool_outputs_over_1mb_offload_out_of_state_journal_and_link_downstream
    repo = fixture_repo
    consumer_script = 'b = ARGV.find { |a| a.start_with?("--blob-file=") }; s = ARGV.find { |a| a.start_with?("--summary=") }; ' \
                      'puts JSON.generate("bytes" => File.binread(b.delete_prefix("--blob-file=")).bytesize, "files" => JSON.parse(s.delete_prefix("--summary="))["files"])'
    tools = {
      "BigProducer" => {"version" => "1.0.0", "role" => "tool",
                        "argv" => [RbConfig.ruby, "-rjson", "-e", 'puts JSON.generate("blob" => "a" * 1_150_000, "summary" => {"files" => 42})', "--"],
                        "inputs" => [], "outputs" => %w[blob summary], "capabilities" => {"network" => false, "writes" => false},
                        "limits" => {"timeout_seconds" => 20, "max_output_bytes" => 2_000_000}},
      "Consumer" => {"version" => "1.0.0", "role" => "tool",
                     "argv" => [RbConfig.ruby, "-rjson", "-e", consumer_script, "--"],
                     "inputs" => %w[blob summary], "outputs" => %w[bytes files], "capabilities" => {"network" => false, "writes" => false},
                     "limits" => {"timeout_seconds" => 20, "max_output_bytes" => 10_000}}
    }
    producer = {"id" => "w-big", "name" => "Big", "kind" => "tool", "tool" => "BigProducer", "inputs" => {}, "after" => [], "before" => "VERIFY"}
    consumer = {"id" => "w-use", "name" => "Use", "kind" => "tool", "tool" => "Consumer",
                "inputs" => {"blob" => {"from" => {"node" => "w-big", "output" => "blob"}},
                             "summary" => {"from" => {"node" => "w-big", "output" => "summary"}}},
                "after" => ["w-big"], "before" => "VERIFY"}
    run = Giraffe::Run.start(config_for(repo, tools: tools, nodes: [producer, consumer]), ticket: TICKET)
    builds = [{"output" => {"questions" => [], "summary" => "Clean"}, "writes" => {"lib/acme/report.rb" => "module Acme\n  class Report\n    def title = \"ok\"\n  end\nend\n"}}]

    state = Giraffe::Harness.new(run, runner: Giraffe::Runners::Scripted.new(script(builds))).run
    assert_equal "verified", state["status"]
    big_rec = state.dig("runtime", "workflow_progress", "w-big")
    assert_equal "completed", big_rec["status"]
    assert_nil big_rec["outputs"]
    assert File.exist?(File.join(run.directory, big_rec["outputs_ref"]))
    assert_operator File.size(Giraffe::LocalStore.sibling(run.path, ".state.jsonl")), :<, 500_000
    assert_equal 1_150_000, state.dig("runtime", "workflow_progress", "w-use", "outputs", "bytes")
    assert_equal 42, state.dig("runtime", "workflow_progress", "w-use", "outputs", "files")
  end

  def test_interrupted_gate_repair_after_verify_start_recovers_back_to_build_instead_of_bypassing_gate
    repo = fixture_repo
    tools = {"Sandi" => {"version" => "1.0.0", "role" => "check", "argv" => [RbConfig.ruby, ".tools/sandi.rb", "--report"],
                         "inputs" => [], "outputs" => %w[pass counts regressed excerpt],
                         "capabilities" => {"network" => false, "writes" => false},
                         "limits" => {"timeout_seconds" => 60, "max_output_bytes" => 20_000}}}
    sandi = {"id" => "w-sandi", "name" => "Sandi", "kind" => "tool", "tool" => "Sandi", "inputs" => {}, "after" => [], "before" => "VERIFY"}
    run = Giraffe::Run.start(config_for(repo, tools: tools, nodes: [sandi]), ticket: TICKET)
    builds = [
      {"output" => {"questions" => [], "summary" => "First draft"}, "writes" => {"lib/acme/report.rb" => "module Acme\n  class Report\n    def title = \"#{'x' * 90}\"\n  end\nend\n"}},
      {"output" => {"questions" => [], "summary" => "Fixed line length"}, "writes" => {"lib/acme/report.rb" => "module Acme\n  class Report\n    def title = \"ok\"\n  end\nend\n"}}
    ]
    # Simulate a crash right after the native w-sandi start event is emitted, before put_artifact / fail runs.
    artifacts = run.store.artifact_log
    crashed = false
    artifacts.define_singleton_method(:check) do |path, **input|
      if !crashed && input.fetch(:metadata)["node"] == "w-sandi"
        crashed = true
        raise Giraffe::Error, "simulated crash after native w-sandi start"
      end
      super(path, **input)
    end

    assert_raises(Giraffe::Error) { Giraffe::Harness.new(run, runner: Giraffe::Runners::Scripted.new(script(builds))).run }
    reloaded = Giraffe::Run.load(run.path)
    assert reloaded.coordinator.check(offline: true).fetch("open_attempts").any? { |a| a["node"] == "w-sandi" }
    refute_nil reloaded.state.dig("runtime", "pending_node_repair")

    # Resuming must finish the interrupted repair transition back to BUILD instead of dispatching ordinary VERIFY.
    final = Giraffe::Harness.new(reloaded, runner: Giraffe::Runners::Scripted.new(script(builds.drop(1)))).run
    assert_equal "verified", final["status"]
    assert_nil final.dig("runtime", "pending_node_repair")
    assert_equal 2, final.dig("runtime", "workflow_progress", "w-sandi", "iteration")
    assert_equal ["failed"], final.dig("runtime", "workflow_progress", "w-sandi", "history").map { |row| row["status"] }
    assert reloaded.coordinator.snapshot.fetch("edges").any? { |e| e["from"] == "w-sandi" && e["to"] == "BUILD" }
  end
end
