# frozen_string_literal: true

require "minitest/autorun"
require "securerandom"
require "tmpdir"
require_relative "../scripts/event_log"
require_relative "../scripts/pinned_graph"
require_relative "../lib/giraffe/workflows/admission"

module LoopEdgeSetup
  def setup
    @dir = Dir.mktmpdir("loop-edge-")
    @path = File.join(dir, "run.jsonl")
    File.write(File.join(dir, "run.state.jsonl"), "{}\n")
    @log, @run_id, @plan = PrGraph::EventLog.new, SecureRandom.uuid, {"loops" => []}
    stub_admission_latest
  end

  def teardown
    saved = original
    Giraffe::Workflows::Admission.define_singleton_method(:latest) { |*args, **kwargs| saved.call(*args, **kwargs) }
    FileUtils.remove_entry(dir)
  end

  private

  attr_reader :dir, :path, :log, :run_id, :plan, :original

  def stub_admission_latest
    @original = Giraffe::Workflows::Admission.method(:latest)
    reader = -> { plan }
    Giraffe::Workflows::Admission.define_singleton_method(:latest) { |*, **| {"config" => {"workflow_snapshot" => reader.call}} }
  end

  def loop_for(trigger, **over)
    {"trigger" => trigger, "target" => "BUILD", "exit" => "checks_pass", "retries" => 2}.merge(over)
  end

  def declared = log.declared_loops(path, run_id).map { |entry| entry["trigger"] }
end

# A declared loop edge from the pinned plan is legal for that run only.
class LoopEdgeTest < Minitest::Test
  include LoopEdgeSetup

  def test_declared_loop_to_build_is_accepted
    @plan = {"loops" => [loop_for("PUBLISH")]}
    assert_equal ["PUBLISH"], declared
  end

  def test_loops_that_are_unbounded_or_misdirected_are_ignored
    @plan = {"loops" => [
      loop_for("VERIFY", "retries" => 0), loop_for("VERIFY", "retries" => "2"), loop_for("VERIFY", "retries" => nil),
      loop_for("VERIFY", "exit" => ""), loop_for("VERIFY", "target" => "PLAN"), loop_for("PLAN", "target" => "BUILD"),
      loop_for("BUILD"), loop_for("DONE"), loop_for("NOPE"), "VERIFY"]}
    assert_empty declared
  end

  def test_free_text_exit_conditions_are_ignored
    @plan = {"loops" => [loop_for("VERIFY", "exit" => "checks pass")]}
    assert_empty declared
  end

  def test_a_missing_journal_declares_no_loop_edge
    FileUtils.rm_f(File.join(dir, "run.state.jsonl"))
    @plan = {"loops" => [loop_for("PUBLISH")]}
    assert_empty declared
  end

  def test_an_unreadable_journal_fails_closed
    Giraffe::Workflows::Admission.define_singleton_method(:latest) { |*, **| raise Errno::EACCES }
    assert_raises(PrGraph::ContractError) { declared }
  end

  def test_event_edge_requires_declaration
    full = edge_event(from: "PUBLISH")
    assert_raises(PrGraph::ContractError) { log.validate_event!(full) }
    assert log.validate_event!(full, loop_edges: [%w[PUBLISH BUILD]])
    assert_raises(PrGraph::ContractError) { log.validate_event!(full.merge("to" => "PLAN"), loop_edges: [%w[PUBLISH BUILD]]) }
  end

  def test_core_red_edges_stay_legal_without_a_plan
    assert log.validate_event!(edge_event(from: "VERIFY"))
  end

  private

  def edge_event(from:)
    {"e" => "edge", "from" => from, "to" => "BUILD", "from_attempt_id" => SecureRandom.uuid, "reason" => "x",
     "v" => 1, "run_id" => run_id, "seq" => 1, "ts" => Time.now.utc.iso8601(6), "session" => "s"}
  end
end

# Named loop exit conditions evaluated by PinnedGraph.
class LoopEdgeExitConditionsTest < Minitest::Test
  include LoopEdgeSetup

  def test_engine_evaluates_all_four_named_loop_exit_conditions
    sha = "a" * 40
    base = exit_base(sha)
    assert_non_approval_exits(base: base, passed: passed_state(sha))
    assert_approval_exit(base: base, sha: sha)
    assert_raises(PrGraph::ContractError) { PrGraph::PinnedGraph.loop_exit_holds?("free text", base) }
  end

  private

  def exit_base(sha)
    {node: "VERIFY", state: {"attempts" => {}, "artifacts" => [], "outcomes" => {}},
     findings: 1, execution_path: path, run_id: run_id, candidate: sha}
  end

  def passed_state(sha)
    aid = SecureRandom.uuid
    {"attempts" => {aid => {"node" => "VERIFY", "state" => "closed"}},
     "artifacts" => [{"attempt_id" => aid, "status" => "current", "candidate_sha" => sha}],
     "outcomes" => {aid => [{"pass" => true}]}}
  end

  def assert_non_approval_exits(base:, passed:)
    refute PrGraph::PinnedGraph.loop_exit_holds?("no_open_findings", base)
    assert PrGraph::PinnedGraph.loop_exit_holds?("no_open_findings", base.merge(findings: 0))
    %w[trigger_passes checks_pass].each { |name| assert_passed_exit(name, base: base, passed: passed) }
  end

  def assert_passed_exit(name, base:, passed:)
    refute PrGraph::PinnedGraph.loop_exit_holds?(name, base)
    assert PrGraph::PinnedGraph.loop_exit_holds?(name, base.merge(state: passed))
  end

  def assert_approval_exit(base:, sha:)
    refute PrGraph::PinnedGraph.loop_exit_holds?("approval_granted", base)
    stub_approved(sha)
    assert PrGraph::PinnedGraph.loop_exit_holds?("approval_granted", base)
    refute PrGraph::PinnedGraph.loop_exit_holds?("approval_granted", base.merge(candidate: "b" * 40))
  end

  def stub_approved(sha)
    approval_plan = {"nodes" => [{"id" => "w-app", "kind" => "approval", "before" => "PUBLISH"}], "dependencies" => {"PUBLISH" => ["w-app"], "w-app" => ["VERIFY"]}}
    approved = {"config" => {"workflow_snapshot" => approval_plan},
                "runtime" => {"workflow_progress" => {"w-app" => {"status" => "completed", "approved_at" => "2026-01-01T00:00:00Z", "candidate_sha" => sha}}}}
    Giraffe::Workflows::Admission.define_singleton_method(:latest) { |*, **| approved }
  end
end
