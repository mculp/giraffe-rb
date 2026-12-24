# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/workflow_live_gate_helpers"
require_relative "support/scratch_node_type"
require_relative "support/harness_fixture"

module AddedNodeFixtures
  include WorkflowLiveGateSupport::Fixtures
  include ScratchNodeType
  GATE = WorkflowLiveGateSupport::GATE
  CHECK = {"id" => "w-check", "kind" => "check", "name" => "Check", "before" => "PUBLISH", "after" => [], "check" => "Gate"}.freeze
  SCRATCH = {"id" => "w-scratch", "kind" => "scratch", "name" => "Scratch", "before" => "PUBLISH", "after" => []}.freeze
  LOOP = {"trigger" => "w-check", "target" => "BUILD", "exit" => "trigger_passes", "retries" => 2}.freeze

  private

  def started(node, loops: [], **overrides) = Giraffe::Run.start(config(workflow: {"nodes" => [node], "loops" => loops}, **overrides), ticket: ticket)
  def checked(source, **overrides) = started(CHECK, workflow_checks: {"Gate" => [RbConfig.ruby, "-e", "exit((#{source}) ? 0 : 1)"]}, **overrides)
  def finish(subject, data: script) = execute(reload(subject), data: data).then { reload(subject) }
  def status(subject) = reload(subject).state["status"]
  def record(subject, node:) = reload(subject).state.dig("runtime", "workflow_progress", node)
  def states(subject, node:) = attempts(reload(subject), node).values.map { |attempt| attempt.values_at("state", "iteration") }
  def result_of(subject, node:) = manifest(subject, id: attempts(reload(subject), node).keys.last)["state"]
  def manifest(subject, id:) = reload(subject).coordinator.snapshot.dig("manifests", id, "result")

  # Runs the block with +name+ of +owner+ replaced by +body+, which receives the original call.
  def replacing(owner, name:, body:)
    original = owner.instance_method(name)
    owner.define_method(name) { |*args, **options| body.call(-> { original.bind_call(self, *args, **options) }) }
    yield
  ensure
    owner.define_method(name, original)
  end
end

# Every node a workflow adds is recorded by the coordinator like a core stage: one attempt each time it runs.
class AddedNodeAttemptsTest < Minitest::Test
  include AddedNodeFixtures

  def test_a_question_holds_an_open_attempt_until_it_is_answered
    subject = waiting_run
    assert_equal [["open", 1]], states(subject, node: "w-question")
    answer_question(subject)
    assert_equal ["draft_pr", record(finish(subject), node: "w-question")["attempt_id"]], [status(subject), attempts(reload(subject), "w-question").keys.first]
    assert_equal [["closed", 1]], states(subject, node: "w-question")
  end

  def test_an_approval_closes_its_attempt_as_completed
    subject = gated_waiting_run
    edit(subject, command: "approve", args: [approval_question(subject)["id"]], id: "yes")
    assert_equal "completed", result_of(subject, node: GATE)
  end

  def test_a_refusal_closes_its_attempt_as_failed
    subject = gated_waiting_run
    edit(subject, command: "request_changes", args: [approval_question(subject)["id"], "Reword"], id: "no")
    assert_equal "failed", result_of(subject, node: GATE)
  end

  def test_a_failed_check_closes_its_attempt_and_the_next_run_opens_another
    flag = File.join(tmp, "pass")
    subject = checked("File.exist?(#{flag.inspect})")
    assert_stopped_by_check(subject)
    File.write(flag, "")
    assert_equal ["draft_pr", [["closed", 1], ["closed", 2]]], [status(finish(subject)), states(subject, node: "w-check")]
  end

  def test_a_new_build_closes_whatever_an_added_node_was_still_deciding
    subject, id = checked("true"), SecureRandom.uuid
    subject.coordinator.open_added_node("w-check", attempt_id: id)
    result = manifest(finish(subject), id: id)
    assert_equal ["failed", "BUILD began a new candidate"], [result["state"], result.dig("recovery", "reason")]
    assert_equal [["closed", 1], ["closed", 2]], states(subject, node: "w-check")
  end

  private

  def assert_stopped_by_check(subject)
    assert_match(/Check exited with status 1/, assert_raises(Giraffe::Error) { execute(subject) }.message)
    assert_equal ["failed", [], [["closed", 1]]], [result_of(subject, node: "w-check"), github.calls, states(subject, node: "w-check")]
  end
end

# What the engine does around a node type: it finishes an interrupted close, and lets an advisory node fail.
class AddedNodeOutcomeTest < Minitest::Test
  include AddedNodeFixtures

  def test_a_run_stopped_before_the_attempt_closed_closes_it_without_doing_the_work_again
    calls = 0
    with_node_type(call: ->(_gate) { (calls += 1).to_s }) do
      subject = stopped_before_close
      assert_equal ["draft_pr", 1, [["closed", 1]]], [status(finish(subject)), calls, states(subject, node: "w-scratch")]
    end
  end

  def test_a_run_stopped_halfway_through_closing_finishes_the_close
    [nil, "It did not pass"].each do |reason|
      with_node_type(call: ->(_gate) { "done" }) { assert_equal ["draft_pr", "closed"], close_interrupted(stopped_before_close, reason: reason) }
    end
  end

  def test_an_advisory_node_that_fails_leaves_a_warning_and_the_run_goes_on
    with_node_type(advisory?: true, call: ->(gate) { gate.fail_gate("no network") }) do
      subject = finish(started(SCRATCH))
      assert_equal ["draft_pr", ["no network"], "completed"], [status(subject), record(subject, node: "w-scratch")["warnings"], result_of(subject, node: "w-scratch")]
    end
  end

  private

  # The result is written and the event that closes the attempt is not.
  def close_interrupted(subject, reason:)
    id, runtime = attempts(reload(subject), "w-scratch").keys.first, PrGraph::Coordinator.const_get(:Runtime)
    closing = -> { subject.coordinator.close_added_node("w-scratch", attempt_id: id, reason: reason) }
    replacing(runtime, name: :emit, body: ->(_original) { raise Interrupt, "stopped before the event" }) { assert_raises(Interrupt, &closing) }
    [status(finish(subject)), attempts(reload(subject), "w-scratch").dig(id, "state")]
  end

  def stopped_before_close
    stop = ->(_original) { raise Interrupt, "stopped before the attempt closed" }
    subject = started(SCRATCH)
    replacing(Giraffe::Workflows::NodeAttempt, name: :close, body: stop) { assert_raises(Interrupt) { execute(subject) } }
    assert_equal ["completed", [["open", 1]]], [record(subject, node: "w-scratch")["status"], states(subject, node: "w-scratch")]
    subject
  end
end

# DONE closes the run, so no other attempt may be open when it starts, and a node placed before it still gets its turn.
class AddedNodeBeforeDoneTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding
  QUESTION = {"id" => "w-question", "kind" => "question", "name" => "Question", "before" => "DONE", "after" => [], "prompt" => "Ship it?"}.freeze

  def test_a_question_before_done_is_answered_and_the_run_delivers
    run = parked_before_done
    run.answer(run.state["questions"].first["id"], text: "Yes")
    deliver(run)
    assert_equal ["delivered", ["closed"]], [run.state["status"], question_attempts(run)]
  end

  def test_done_waits_for_an_open_question_by_name_and_cannot_start
    run = parked_before_done
    assert_equal ["blocked", ["Waiting for Question"]], graph_row(run, node: "DONE").values_at("status", "blocked_reasons")
    error = assert_raises(PrGraph::Coordinator::CoordinatorError) { run.coordinator.start("DONE") }
    assert_match(/DONE requires Question/, error.message)
  end

  private

  def parked_before_done
    @github = PostGitHub.new
    start(workflow: {"finish" => "DONE", "nodes" => [QUESTION]}).tap do |run|
      deliver(run)
      assert_equal ["waiting_for_answers", ["open"]], [run.state["status"], question_attempts(run)]
    end
  end

  def deliver(run) = execute(run, data: post_publication_script, feedback: CleanFeedback.new)
  def question_attempts(run) = run.coordinator.snapshot["attempts"].values.select { |row| row["node"] == "w-question" }.map { |row| row["state"] }
end

# Runs that outlive one process or one release: mirrored, restored, or pinned by an earlier engine.
class AddedNodeCompatibilityTest < Minitest::Test
  include AddedNodeFixtures

  def test_a_run_a_check_sent_back_to_build_still_syncs_and_restores
    subject = finish(checked("File.read('app.rb').include?('again')", loops: [LOOP], store: "mirrored", backend: "temper"), data: script_with_repair)
    assert_equal [["closed", 1], ["closed", 2]], states(subject, node: "w-check")
    assert subject.sync["synced"], subject.sync.inspect
    assert_equal states(subject, node: "w-check"), states(restored(subject), node: "w-check")
  end

  def test_a_plan_pinned_before_node_types_finishes_without_added_attempts
    subject = replacing(Giraffe::Workflows::Compiler, name: :compile, body: method(:without_node_types)) { checked("true") }
    refute subject.workflow.key?("node_types")
    assert_equal ["draft_pr", [], "completed"], [status(finish(subject)), states(subject, node: "w-check"), record(subject, node: "w-check")["status"]]
  end

  private

  def script_with_repair
    again = script["build"].first.merge("writes" => {"app.rb" => "puts 'fixed again'\n"})
    script.merge("build" => script["build"] + [again], "review" => script["review"] * 2, "audit" => script["audit"] * 2)
  end

  def restored(subject)
    path, = Giraffe::Run.restore(subject.id, where: {context: "+test/runs"}, ticket: ticket["id"], destination: File.join(tmp, "restored"))
    Giraffe::Run.load(path)
  end

  # The plan as the compiler wrote it before node types had versions.
  def without_node_types(compile)
    plan = compile.call.except("node_types", "digest")
    plan.merge("digest" => Giraffe::Workflows::Contract.digest(plan))
  end
end
