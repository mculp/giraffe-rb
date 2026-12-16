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
require_relative "support/core_tool_repair_fixture"

class ToolGateRepairTest < Minitest::Test
  include CoreToolRepairFixture

  def test_sandi_gate_failure_routes_through_harness_repair_and_passes_verify
    run = start_sandi_gate_run
    state = run_harness(run, builds: sandi_repair_builds)
    assert_equal "verified", state["status"]
    assert_repaired_gate_record(state: state)
    assert_native_repair_edge(run: run)
  end





  private def assert_repaired_gate_record(state:)
    rec = state.dig("runtime", "workflow_progress", "w-sandi")
    assert_equal "completed", rec["status"]
    assert_equal 2, rec["iteration"]
    assert_equal ["failed"], rec["history"].map { |row| row["status"] }
    assert_replaced_failure_evidence(rec)
  end

  private def assert_replaced_failure_evidence(record)
    failed = record["history"].first
    assert_nil failed["evidence"]
    refute_equal failed["candidate_sha"], record["candidate_sha"]
  end

  private def assert_native_repair_edge(run:)
    edges = run.coordinator.snapshot.fetch("edges")
    assert edges.any? { |e| e["from"] == "w-sandi" && e["to"] == "BUILD" && e["reason"].include?("tool_blocked: Sandi failed") }
    refute edges.any? { |e| e["from"] == "VERIFY" && e["to"] == "BUILD" }, "native tool-node repair must not emit a synthetic VERIFY edge"
  end
end

class LargeToolOutputTest < Minitest::Test
  include CoreToolRepairFixture

  def test_large_tool_outputs_over_1mb_offload_out_of_state_journal_and_link_downstream
    run = Giraffe::Run.start(config_for(fixture_repo, tools: LINKED_OUTPUT_TOOLS, nodes: LINKED_OUTPUT_NODES), ticket: TICKET)
    state = run_harness(run, builds: [report_build("Clean", title: "ok")])
    assert_equal "verified", state["status"]
    assert_offloaded_producer_output(state: state, run: run)
    assert_consumed_output(state: state)
  end

  CONSUMER_SCRIPT = 'b = ARGV.find { |a| a.start_with?("--blob-file=") }; s = ARGV.find { |a| a.start_with?("--summary=") }; ' \
                    'puts JSON.generate("bytes" => File.binread(b.delete_prefix("--blob-file=")).bytesize, "files" => JSON.parse(s.delete_prefix("--summary="))["files"])'
  LINKED_OUTPUT_TOOLS = {
    "BigProducer" => {"version" => "1.0.0", "role" => "tool",
                      "argv" => [RbConfig.ruby, "-rjson", "-e", 'puts JSON.generate("blob" => "a" * 1_150_000, "summary" => {"files" => 42})', "--"],
                      "inputs" => [], "outputs" => %w[blob summary], "capabilities" => {"network" => false, "writes" => false},
                      "limits" => {"timeout_seconds" => 20, "max_output_bytes" => 2_000_000}},
    "Consumer" => {"version" => "1.0.0", "role" => "tool",
                   "argv" => [RbConfig.ruby, "-rjson", "-e", CONSUMER_SCRIPT, "--"],
                   "inputs" => %w[blob summary], "outputs" => %w[bytes files], "capabilities" => {"network" => false, "writes" => false},
                   "limits" => {"timeout_seconds" => 20, "max_output_bytes" => 10_000}}
  }.freeze

  LINKED_OUTPUT_NODES = [
    {"id" => "w-big", "name" => "Big", "kind" => "tool", "tool" => "BigProducer", "inputs" => {}, "after" => [], "before" => "VERIFY"},
    {"id" => "w-use", "name" => "Use", "kind" => "tool", "tool" => "Consumer",
              "inputs" => {"blob" => {"from" => {"node" => "w-big", "output" => "blob"}},
                           "summary" => {"from" => {"node" => "w-big", "output" => "summary"}}},
              "after" => ["w-big"], "before" => "VERIFY"}
  ].freeze

  private def assert_offloaded_producer_output(state:, run:)
    big_rec = state.dig("runtime", "workflow_progress", "w-big")
    assert_equal "completed", big_rec["status"]
    assert_nil big_rec["outputs"]
    assert File.exist?(File.join(run.directory, big_rec["outputs_ref"]))
    assert_operator File.size(Giraffe::LocalStore.sibling(run.path, ".state.jsonl")), :<, 500_000
  end

  private def assert_consumed_output(state:)
    assert_equal 1_150_000, state.dig("runtime", "workflow_progress", "w-use", "outputs", "bytes")
    assert_equal 42, state.dig("runtime", "workflow_progress", "w-use", "outputs", "files")
  end
end

class InterruptedToolGateRepairTest < Minitest::Test
  include CoreToolRepairFixture

  def test_interrupted_gate_repair_after_verify_start_recovers_back_to_build_instead_of_bypassing_gate
    run = start_sandi_gate_run
    builds = sandi_repair_builds
    # Simulate a crash right after the native w-sandi start event is emitted, before put_artifact / fail runs.
    interrupt_first_gate_artifact(run: run)

    reloaded = assert_gate_was_interrupted(run: run, builds: builds)

    # Resuming must finish the interrupted repair transition back to BUILD instead of dispatching ordinary VERIFY.
    assert_resumed_repair(reloaded: reloaded, builds: builds)
  end





  private def interrupt_first_gate_artifact(run:)
    artifacts = run.store.artifact_log
    guarded = InterruptedArtifactCheck.new(artifacts.method(:check))
    artifacts.define_singleton_method(:check) { |path, **input| guarded.check(path, **input) }
  end

  class InterruptedArtifactCheck
    def initialize(original)
      @original = original
      @crashed = false
    end

    def check(path, **input)
      crash if !crashed && input.fetch(:metadata)["node"] == "w-sandi"
      original.call(path, **input)
    end

    private

    attr_reader :original, :crashed

    def crash
      @crashed = true
      raise Giraffe::Error, "simulated crash after native w-sandi start"
    end
  end

  private def assert_gate_was_interrupted(run:, builds:)
    assert_raises(Giraffe::Error) { run_harness(run, builds: builds) }
    reloaded = Giraffe::Run.load(run.path)
    assert reloaded.coordinator.check(offline: true).fetch("open_attempts").any? { |a| a["node"] == "w-sandi" }
    refute_nil reloaded.state.dig("runtime", "pending_node_repair")
    reloaded
  end

  private def assert_resumed_repair(reloaded:, builds:)
    final = run_harness(reloaded, builds: builds.drop(1))
    assert_equal "verified", final["status"]
    assert_nil final.dig("runtime", "pending_node_repair")
    assert_sandi_retried(final)
    assert reloaded.coordinator.snapshot.fetch("edges").any? { |e| e["from"] == "w-sandi" && e["to"] == "BUILD" }
  end

  private def assert_sandi_retried(state)
    assert_equal 2, state.dig("runtime", "workflow_progress", "w-sandi", "iteration")
    assert_equal ["failed"], state.dig("runtime", "workflow_progress", "w-sandi", "history").map { |row| row["status"] }
  end
end
