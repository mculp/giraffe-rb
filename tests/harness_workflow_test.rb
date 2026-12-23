# frozen_string_literal: true

require_relative "support/harness_fixture"

class HarnessPlanWorkflowTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_workflow_stops_after_plan_and_never_admits_a_writer
    run = assert_workflow_stops_plan
    assert_workflow_stops_plan_for_workflow_stops_plan_and(run)
    assert_workflow_stops_plan_for_workflow_stops_plan_and_2(run)
  end

  private def assert_workflow_stops_plan
    options = {"model" => "haiku", "budget" => 0.5, "prompt" => "Preserve input"}
    run = start(workflow_models: ["haiku"], workflow: {"finish" => "PLAN", "settings" => {"PLAN" => options}})
    execute(run)
    assert_equal "planned", run.state["status"]
    run
  end

  private def assert_workflow_stops_plan_for_workflow_stops_plan_and(run)
    assert_equal "plan", runner.calls.last[:step]
    assert_equal "haiku", runner.calls.last[:model]
    assert_equal 0.5, runner.calls.last[:budget_usd]
    assert_includes runner.calls.last[:prompt], "Preserve input"
    assert_raises(PrGraph::Coordinator::CoordinatorError) { run.coordinator.start("BUILD", worktree: File.join(run.directory, "worktree")) }
  end

  private def assert_workflow_stops_plan_for_workflow_stops_plan_and_2(run)
    execute(Giraffe::Run.load(run.path), data: {})
    assert_empty runner.calls
    assert_empty github.calls
    assert_raises(Giraffe::Error) { run.cancel }
    refute run.cancel_requested?
  end

  def test_a_workflow_ending_at_plan_finishes_with_build_removed
    run = start(workflow_models: ["haiku"], workflow: {"finish" => "PLAN", "removed" => ["BUILD"]})
    execute(run)
    assert_equal "planned", run.state["status"]
  end

  def test_a_pre_delivery_workflow_pin_can_resume_through_its_original_ending
    settings, previous_signature, pin = read_settings
    run, runner = plan_workflow_read_runner(settings: settings, pin: pin)
    resumed = plan_workflow_read_resumed(run: run, runner: runner)
    assert_contract(resumed: resumed, previous_signature: previous_signature)
  end

  private def read_settings
    settings = config(workflow: {"finish" => "PLAN"})
    previous_signature = "9415ed914ccb923b0ed53843ac01e56d6a247df46779e2a6a4f28751b003703b"
    pin = settings.pinned["workflow_snapshot"].except("digest").merge("contract" => previous_signature)
    pin["digest"] = Giraffe::Workflows::Contract.digest(pin)
    [settings, previous_signature, pin]
  end

  private def plan_workflow_read_runner(settings:, pin:)
    run = Giraffe::Run.start(settings.pinned(pin), ticket: ticket)
    data = script
    data["triage"].unshift("questions" => ["Which greeting?"])
    runner = Giraffe::Runners::Scripted.new(data)
    [run, runner]
  end

  private def plan_workflow_read_resumed(run:, runner:)
    execute(run, data: runner)
    run.answer(run.state["questions"].first["id"], text: "Keep it friendly")
    resumed = Giraffe::Run.load(run.path)
    execute(resumed, data: runner)
    resumed
  end

  private def assert_contract(resumed:, previous_signature:)
    assert_equal "planned", resumed.state["status"]
    assert_equal previous_signature, resumed.workflow["contract"]
    assert_empty github.calls
  end
end

class HarnessWorkflowStepReplayTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_workflow_replays_question_check_and_review_then_stops_at_verify
    run, runner, local = plan_workflow_assert_runner
    assert_local(local: local, runner: runner, run: run)
  end

  private def plan_workflow_assert_runner
    run = plan_workflow_start_run
    runner = read_runner_for_workflow_replays_question_check(run)
    run = plan_workflow_assert_text(run)
    local = plan_workflow_assert_publication(run: run, runner: runner)
    [run, runner, local]
  end

  private def assert_local(local:, runner:, run:)
    review = assert_steps(local: local, runner: runner)
    plan_workflow_assert_review(review: review, run: run)
  end

  private def plan_workflow_start_run
    nodes = [workflow_node("question", before: "BUILD", prompt: "Preferred greeting?"),
             workflow_node("review", before: "VERIFY", prompt: "Verify localization", after: ["w-check"]),
             workflow_node("check", before: "VERIFY", check: "Check 1")]
    run = start(workflow: {"finish" => "VERIFY", "nodes" => nodes})
  end

  private def read_runner_for_workflow_replays_question_check(run)
    data = script
    data["review"] *= 2
    runner = Giraffe::Runners::Scripted.new(data)
    execute(run, data: runner)
    runner
  end

  private def plan_workflow_assert_text(run)
    question = run.state["questions"].first
    assert_equal "Preferred greeting?", question["text"]
    run.answer(question.fetch("id"), text: "Keep it friendly")
    run = Giraffe::Run.load(run.path)
  end

  private def plan_workflow_assert_publication(run:, runner:)
    execute(run, data: runner)
    assert_equal "verified", run.state["status"]
    local = cli("observe", run.id, "--runs-dir", run.config["runs_dir"]).fetch("run")
    assert_nil local["publication"]
    local
  end

  private def assert_steps(local:, runner:)
    refute_includes local["steps"], "PUBLISH"
    publish = local["nodes"].find { |node| node["id"] == "PUBLISH" }
    assert_equal ["out_of_scope", "finish at verify: this run ends before PUBLISH"], publish.values_at("run_state", "reason")
    assert_includes runner.calls.find { |c| c[:step] == "build" }[:prompt], "Keep it friendly"
    review = runner.calls.select { |c| c[:step] == "review" }.last
  end

  private def plan_workflow_assert_review(review:, run:)
    assert_includes review[:prompt], "Verify localization"
    refute review[:writable]
    assert_equal %w[w-question w-check w-review], run.state.dig("runtime", "workflow_progress").keys
    assert_raises(PrGraph::Coordinator::CoordinatorError) { run.coordinator.start("PUBLISH", worktree: File.join(run.directory, "worktree")) }
    assert_empty github.calls
  end
end

class HarnessApprovalWorkflowTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_workflow_requires_an_explicit_decision_on_the_exact_verified_candidate
    run = assert_workflow_requires_explicit_for_workflow_requires_explicit_decision
    assert_workflow_requires_explicit(run)
  end

  private def assert_workflow_requires_explicit_for_workflow_requires_explicit_decision
    run = start_run_for_workflow_requires_explicit_decision
    question, tree = approval_workflow_assert_candidate_sha(run)
    revision = approval_workflow_assert_revision(run: run, tree: tree, question: question)
    changed, approval = assert_changed(tree: tree, revision: revision, run: run, question: question)
    run = assert_changed_for_workflow_requires_explicit_decision(changed: changed, approval: approval, run: run, question: question)
  end

  private def start_run_for_workflow_requires_explicit_decision
    require_relative "../lib/giraffe/controller"
    nodes = [workflow_node("approval", before: "PUBLISH", prompt: "Review the greeting")]
    run = start(workflow: {"nodes" => nodes, "finish" => "PUBLISH"})
    execute(run)
    run
  end

  private def approval_workflow_assert_candidate_sha(run)
    question = run.state["questions"].first
    assert_equal "approval", question["kind"]
    tree = File.join(run.directory, "worktree")
    assert_equal git.head(tree), question.fetch("candidate_sha")
    [question, tree]
  end

  private def approval_workflow_assert_revision(run:, tree:, question:)
    assert_raises(PrGraph::Coordinator::CoordinatorError) { run.coordinator.start("PUBLISH", worktree: tree) }
    assert_raises(Giraffe::Error) { run.answer(question["id"], text: "Yes") }
    execute(Giraffe::Run.load(run.path), data: {})
    assert_empty github.calls
    revision = run.state["revision"]
  end

  private def assert_changed(tree:, revision:, run:, question:)
    changed = File.join(tree, "not-approved")
    File.write(changed, "unreviewed")
    approval = Giraffe::Controller.new(expected_revision: revision)
    assert_raises(Giraffe::Error) { approval.change(run, command: "approve", args: [question["id"]]) }
    [changed, approval]
  end

  private def assert_changed_for_workflow_requires_explicit_decision(changed:, approval:, run:, question:)
    File.unlink(changed)
    approval.change(run, command: "approve", args: [question["id"]])
    assert_equal "paused", run.state["status"]
    assert_empty github.calls
    run = Giraffe::Run.load(run.path)
  end

  private def assert_workflow_requires_explicit(run)
    execute(run, data: script)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 1, github.calls.size
  end

  def test_approval_records_the_actor_and_exposes_the_gate_view
    run, question = read_question
    assert_diff_summary(run: run, question: question)
    assert_approved_at(run)
  end

  private def read_question
    require_relative "../lib/giraffe/controller"
    run = start(workflow: {"finish" => "PUBLISH", "nodes" => [workflow_node("approval", before: "PUBLISH", prompt: "Review the greeting")]})
    execute(run)
    question = run.state["questions"].first
    [run, question]
  end

  private def assert_diff_summary(run:, question:)
    assert_equal git.head(File.join(run.directory, "worktree")), question["candidate_sha"]
    assert_match(/1 file changed/, question["diff_summary"])
    assert_match(/\A[0-9a-f]{64}\z/, question["verification_sha256"])
    refute_includes JSON.generate(question), run.directory
    Giraffe::Workflows::Approval.new(run, id: question["id"], actor: "alex", request_id: "req-1").accept!
  end

  private def assert_approved_at(run)
    row = run.state.dig("runtime", "workflow_progress", "w-approval")
    assert_equal %w[Approved alex req-1], row.values_at("result", "actor", "request_id")
    assert row["approved_at"]
  end

  def test_requesting_changes_blocks_publication_and_keeps_the_run_paused
    run, question = read_question_for_requesting_changes_blocks_publication
    approval_workflow_assert_question(run: run, question: question)
    assert_requesting_changes_blocks(run)
  end

  private def read_question_for_requesting_changes_blocks_publication
    require_relative "../lib/giraffe/controller"
    run = start(workflow: {"finish" => "PUBLISH", "nodes" => [workflow_node("approval", before: "PUBLISH", prompt: "Review the greeting")]})
    execute(run)
    question = run.state["questions"].first
    [run, question]
  end

  private def approval_workflow_assert_question(run:, question:)
    Giraffe::Workflows::Approval.new(run, id: question["id"], actor: "alex", request_id: "req-2").request_changes!("Reword it")
    row = run.state.dig("runtime", "workflow_progress", "w-approval")
    assert_equal %w[ChangesRequested alex req-2 Reword\ it], row.values_at("result", "actor", "request_id", "note")
    refute row.key?("approved_at")
    assert_equal "paused", run.state["status"]
  end

  private def assert_requesting_changes_blocks(run)
    assert_raises(PrGraph::Coordinator::CoordinatorError) { run.coordinator.start("PUBLISH", worktree: File.join(run.directory, "worktree")) }
    assert_empty github.calls
  end
end

class HarnessWorkflowCheckHistoryTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_workflow_blocks_and_retries_a_failed_check_without_rebuilding
    proof, run = workflow_check_history_assert_proof
    workflow_check_history_assert_audit(run: run, proof: proof)
    row = assert_attempts(run)
    assert_attempts_for_workflow_blocks_and_retries(row: row, proof: proof)
  end

  private def workflow_check_history_assert_proof
    gate = workflow_node("check", before: "VERIFY", check: "Extra")
    proof = File.join(tmp, "ready")
    run = start(workflow_checks: {"Extra" => ["test", "-f", proof]}, workflow: {"nodes" => [gate], "finish" => "VERIFY"})
    assert_match(/Check exited/, assert_raises(Giraffe::Error) { execute(run) }.message)
    [proof, run]
  end

  private def workflow_check_history_assert_audit(run:, proof:)
    assert_equal "failed", run.state.dig("runtime", "workflow_progress", "w-check", "status")
    assert_empty github.calls
    File.write(proof, "ready")
    execute(run)
    assert_equal ["audit"], runner.calls.map { |c| c[:step] }
  end

  private def assert_attempts(run)
    assert_equal 2, run.state.dig("runtime", "workflow_progress", "w-check", "iteration")
    assert_equal "verified", run.state["status"]
    row = Giraffe::GraphView.new(run).snapshot["nodes"].find { |node| node["id"] == "w-check" }
    assert_equal %w[failed completed], row["attempts"].map { |a| a["state"] }
    row
  end

  private def assert_attempts_for_workflow_blocks_and_retries(row:, proof:)
    assert row["attempts"].all? { |a| a["evidence_sha256"]&.size == 64 }
    refute_includes JSON.generate(row), proof
  end

  def test_a_past_attempt_exposes_its_definition_settings_and_evidence
    run, nodes, plan = read_nodes
    build = workflow_check_history_assert_digest(run: run, plan: plan, nodes: nodes)
    assert_repro_report(build: build, plan: plan)
    assert_empty plan["evidence_digests"].keys & %w[implementation_plan]
  end

  private def read_nodes
    run = start(workflow: {"finish" => "PUBLISH", "settings" => {"PLAN" => {"prompt" => "Be brief"}}}, **investigating)
    execute(run)
    nodes = Giraffe::GraphView.new(run).snapshot["nodes"].to_h { |node| [node["id"], node] }
    plan = nodes.fetch("PLAN")["attempts"].last
    [run, nodes, plan]
  end

  private def workflow_check_history_assert_digest(run:, plan:, nodes:)
    assert_equal run.workflow["id"], plan.dig("definition", "id")
    assert_equal run.workflow["digest"], plan.dig("definition", "digest")
    assert_equal Giraffe::Workflows::Contract.digest({"prompt" => "Be brief"}), plan["settings_sha256"]
    build = nodes.fetch("BUILD")["attempts"].last
  end

  private def assert_repro_report(build:, plan:)
    assert_equal Giraffe::Workflows::Contract.digest({}), build["settings_sha256"]
    assert_equal 64, build["evidence_digests"].fetch("implementation_plan").size
    assert_equal 64, plan["evidence_digests"].fetch("triage_brief").size
    assert_equal 64, plan["evidence_digests"].fetch("investigation_report").size
    assert_equal 64, plan["evidence_digests"].fetch("repro_report").size
  end
end

class HarnessWorkflowRepairTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_workflow_repair_reopens_the_gate_before_the_next_build
    runner, run = read_runner_for_workflow_repair_reopens_gate
    controller, first = read_controller(run: run, runner: runner)
    second = workflow_repair_assert_second(run: run, runner: runner)
    workflow_repair_assert_first(first: first, second: second, controller: controller, run: run)
    assert_attempts_for_workflow_repair_reopens_gate(run: run, runner: runner)
  end

  private def read_runner_for_workflow_repair_reopens_gate
    require_relative "../lib/giraffe/controller"
    runner = repair_runner
    gate = workflow_node("approval", before: "BUILD", prompt: "Permit this build?")
    run = start(workflow: {"finish" => "VERIFY", "nodes" => [gate]})
    [runner, run]
  end

  private def read_controller(run:, runner:)
    controller = Giraffe::Controller.new({})
    execute(run, data: runner)
    first = run.state["questions"].fetch(0)["id"]
    controller.change(run, command: "approve", args: [first])
    [controller, first]
  end

  private def workflow_repair_assert_second(run:, runner:)
    execute(run, data: runner)
    assert_equal "waiting_for_answers", run.state["status"]
    assert_equal 1, runner.calls.count { |call| call[:step] == "build" }
    second = run.state["questions"].fetch(0)["id"]
  end

  private def workflow_repair_assert_first(first:, second:, controller:, run:)
    refute_equal first, second
    assert_raises(Giraffe::Error) { controller.change(run, command: "approve", args: [first]) }
    assert_raises(PrGraph::Coordinator::CoordinatorError) { run.coordinator.start("BUILD", worktree: File.join(run.directory, "worktree")) }
    controller.change(run, command: "approve", args: [second])
  end

  private def assert_attempts_for_workflow_repair_reopens_gate(run:, runner:)
    execute(run, data: runner)
    assert_equal "verified", run.state["status"]
    assert_equal 2, runner.calls.count { |call| call[:step] == "build" }
    node = Giraffe::GraphView.new(run).snapshot["nodes"].find { |row| row["id"] == "w-approval" }
    assert_equal %w[superseded completed], node["attempts"].map { |attempt| attempt["state"] }
  end

  def test_workflow_repair_requires_a_new_decision_on_the_new_candidate
    runner, run = read_runner_for_workflow_repair_requires_new
    question = read_question_for_workflow_repair_requires_new(run: run, runner: runner)
    next_question = assert_candidate_sha_for_workflow_repair_requires_new(run: run, question: question)
    assert_attempts_for_workflow_repair_requires_new(run: run, question: question)
    assert_next_question(run: run, next_question: next_question, runner: runner)
  end

  private def read_runner_for_workflow_repair_requires_new
    require_relative "../lib/giraffe/controller"
    runner = repair_runner
    gate = workflow_node("approval", before: "VERIFY", prompt: "May this candidate go to Verify?")
    run = start(workflow: {"finish" => "VERIFY", "nodes" => [gate]})
    [runner, run]
  end

  private def read_question_for_workflow_repair_requires_new(run:, runner:)
    execute(run, data: runner)
    question = run.state["questions"].fetch(0)
    Giraffe::Controller.new({}).change(run, command: "approve", args: [question["id"]])
    execute(run, data: runner)
    question
  end

  private def assert_candidate_sha_for_workflow_repair_requires_new(run:, question:)
    assert_equal "waiting_for_answers", run.state["status"]
    next_question = run.state["questions"].fetch(0)
    refute_equal question["candidate_sha"], next_question["candidate_sha"]
    refute_equal question["id"], next_question["id"]
    next_question
  end

  private def assert_attempts_for_workflow_repair_requires_new(run:, question:)
    assert_raises(Giraffe::Error) { Giraffe::Controller.new({}).change(run, command: "approve", args: [question["id"]]) }
    assert_raises(PrGraph::Coordinator::CoordinatorError) { run.coordinator.start("VERIFY", worktree: File.join(run.directory, "worktree")) }
    row = Giraffe::GraphView.new(run).snapshot["nodes"].find { |node| node["id"] == "w-approval" }
    assert_equal %w[superseded waiting_for_answers], row["attempts"].map { |a| a["state"] }
    refute row.key?("approved_at")
  end

  private def assert_next_question(run:, next_question:, runner:)
    Giraffe::Controller.new({}).change(run, command: "approve", args: [next_question["id"]])
    execute(run, data: runner)
    assert_equal "verified", run.state["status"]
    assert_empty github.calls
  end
end

class HarnessWorkflowRepairEvidenceTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_workflow_repeated_reply_is_not_new_evidence_for_an_unchanged_failed_candidate
    run, question = assert_text_for_workflow_repeated_reply_not
    assert_question_for_workflow_repeated_reply_not(run: run, question: question)
    assert_equal "verified", run.state["status"]
  end

  private def assert_text_for_workflow_repeated_reply_not
    run = answer_reopened_gate("Hello")
    assert_equal "waiting_for_answers", run.state["status"]
    question = run.state["questions"].fetch(0)
    assert_match(/VERIFY stays red/, question.fetch("text"))
    [run, question]
  end

  private def assert_question_for_workflow_repeated_reply_not(run:, question:)
    assert_equal 1, calls_to("audit").size
    assert_equal 1, calls_to("review").size
    assert_empty github.calls
    run.answer(question["id"], text: "Verified the requested greeting locally.")
    execute(run, data: runner)
  end

  def test_workflow_changed_reply_can_inform_a_repair_without_an_edit
    run = answer_reopened_gate("The existing greeting matches the updated wording.")
    assert_equal "verified", run.state["status"]
    assert_equal 2, calls_to("audit").size
  end
end
