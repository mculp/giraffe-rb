# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/workflow_promotion_helpers"

# Workflow promotion chain integrity, base digest preservation, and tamper rejection.
class WorkflowsPromotionChainTest < Minitest::Test
  include WorkflowPromotionSupport::Fixtures
  Promotion = Giraffe::Workflows::Promotion
  Edit = Giraffe::Workflows::Edit
  Contract = Giraffe::Workflows::Contract

  def test_workflow_chain_accepts_promotion_and_preserves_base_digest_and_restore
    promoted = Promotion.grow(draft_plan)
    assert_promoted_steps(promoted)
    rows = promoted_chain_rows(promoted)
    assert_chain_replay_and_restore(rows, promoted: promoted)
    assert_subject_anchored(rows)
  end

  def test_continuing_to_done_restores_a_done_the_draft_pr_workflow_removed
    promoted = Promotion.grow(draft_plan.merge("removed" => %w[DONE DESC-SYNC]))
    assert_equal [%w[DESC-SYNC], "DONE"], [promoted["removed"], promoted["steps"].last]
    Giraffe::Workflows::Validation.new(config).plan!(promoted)
  end

  def test_workflow_chain_accepts_promotion_after_live_gate_insertion_and_rejects_tampering
    proposal = Edit.propose({"status" => "running", "snapshot" => draft_plan, "revision" => 1, "attempts" => {}, "events" => []}, node_type: "approval", before: "PUBLISH")
    promoted = Promotion.grow(proposal["snapshot"])
    assert_equal [draft_plan["digest"], true, "DONE"], [promoted["base_digest"], promoted["steps"].include?("w-human-approval-before-publish"), promoted["steps"].last]
    rows = gated_and_promoted_rows(proposal, promoted: promoted)
    assert_tampered_promotions_rejected(rows, promoted: promoted)
  end

  private

  def assert_promoted_steps(promoted)
    assert_equal ["DONE", draft_plan["digest"]], [promoted["finish"], promoted["base_digest"]]
    assert_equal draft_plan["steps"], promoted["steps"].first(draft_plan["steps"].size)
    assert_equal %w[CI-WATCH BOT-FEEDBACK VALIDATE REVIEW-APP DESC-SYNC DONE], promoted["steps"].drop(draft_plan["steps"].size)
  end

  def promoted_chain_rows(promoted)
    marker = {"id" => 2, "parent_revision_id" => 1, "actor" => "operator", "request_id" => "req-p1", "run_id" => RUN_ID, "promotion" => {"from" => "PUBLISH", "to" => "DONE"}}
    row1 = {"version" => 1, "run_id" => RUN_ID, "revision" => 1, "status" => "draft_pr", "config" => {"workflow_snapshot" => draft_plan}}
    row2 = {"version" => 1, "run_id" => RUN_ID, "revision" => 2, "status" => "paused", "workflow_revision" => marker, "config" => {"workflow_snapshot" => promoted},
            "runtime" => {"sync_checkpoint" => {"workflow_chain" => [{"id" => 1, "snapshot" => draft_plan, "revision" => nil}, {"id" => 2, "snapshot" => promoted, "revision" => marker}]}}}
    [row1, row2]
  end

  def assert_chain_replay_and_restore(rows, promoted:)
    assert_equal [2, draft_plan, promoted, 2],
                 [Giraffe::RunState.workflow_chain(rows).size, Giraffe::RunState.workflow_at(rows, position: 0),
                  Giraffe::RunState.workflow_at(rows, position: 1), Giraffe::RunState.restore_rows(rows.last).size]
  end

  def assert_subject_anchored(rows)
    graph, node = {"artifacts" => [], "attempts" => {}, "edges" => []}, {"id" => "w-x", "before" => "BUILD"}
    before = Giraffe::Workflows::Progress.new(state: {"config" => rows[0]["config"]}, graph: graph).subject(node)
    after = Giraffe::Workflows::Progress.new(state: {"config" => rows[1]["config"]}, graph: graph).subject(node)
    assert_equal before, after
  end

  def gated_and_promoted_rows(proposal, promoted:)
    m2 = {"id" => 2, "parent_revision_id" => 1, "actor" => "op", "request_id" => "r2", "run_id" => RUN_ID, "insertion_point" => proposal["insertion_point"]}
    m3 = {"id" => 3, "parent_revision_id" => 2, "actor" => "op", "request_id" => "r3", "run_id" => RUN_ID, "promotion" => {"from" => "PUBLISH", "to" => "DONE"}}
    rows = [chain_row(1, snapshot: draft_plan), chain_row(2, snapshot: proposal["snapshot"], extra: {"workflow_revision" => m2}), chain_row(3, snapshot: promoted, extra: {"workflow_revision" => m3})]
    assert_equal 3, Giraffe::RunState.workflow_chain(rows).size
    rows
  end

  def chain_row(rev, snapshot:, extra: {})
    {"version" => 1, "run_id" => RUN_ID, "revision" => rev, "config" => {"workflow_snapshot" => snapshot}}.merge(extra)
  end

  def assert_tampered_promotions_rejected(rows, promoted:)
    tamper_mutators(promoted).each { |mutator| assert_tampered(rows, mutator: mutator) }
    pre_delivery = draft_plan.merge("contract" => Contract::PRE_DELIVERY_SIGNATURE)
    m2 = {"id" => 2, "parent_revision_id" => 1, "actor" => "op", "request_id" => "r3", "run_id" => RUN_ID, "promotion" => {"from" => "PUBLISH", "to" => "DONE"}}
    assert_raises(Giraffe::Error) { Giraffe::RunState.latest([chain_row(1, snapshot: pre_delivery), chain_row(2, snapshot: Promotion.grow(pre_delivery), extra: {"workflow_revision" => m2})]) }
  end

  def tamper_mutators(promoted)
    [->(r) { r[2]["workflow_revision"]["promotion"] = {"from" => "VERIFY", "to" => "DONE"} }, ->(r) { r[2]["workflow_revision"]["parent_revision_id"] = 1 },
     ->(r) { r[2]["config"]["workflow_snapshot"]["digest"] = "0" * 64 }, ->(r) { r[2]["config"]["workflow_snapshot"]["nodes"] = [] },
     ->(r) { r[2]["config"]["workflow_snapshot"]["steps"] = promoted["steps"] - ["CI-WATCH"] }]
  end

  def assert_tampered(rows, mutator:)
    copy = Marshal.load(Marshal.dump(rows))
    mutator.call(copy)
    assert_raises(Giraffe::Error) { Giraffe::RunState.latest(copy) }
  end
end

# End-to-end promotion of finished draft PR runs, control/CLI refusals, and resume through DONE.
class WorkflowsPromotionLiveTest < Minitest::Test
  include WorkflowPromotionSupport::Fixtures
  Promotion = Giraffe::Workflows::Promotion
  Edit = Giraffe::Workflows::Edit
  Invalid = Giraffe::Workflows::Invalid

  def test_finished_draft_pr_run_promotes_and_resumes_through_done_without_duplicate_pr
    subject, github, feedback = start_draft_pr_run
    assert_initial_draft_pr(subject, github: github)
    assert_promote_and_replay(subject)
    assert_resumed_delivery(subject, github: github, feedback: feedback)
  end

  def test_ineligible_and_stale_promote_requests_are_refused_without_mutating_state
    subject, _github, _feedback = start_draft_pr_run
    assert_stale_promote_refused(subject)
    assert_read_only_promote_refused(subject)
    assert_cli_promote_refused_for_done_plan
  end

  private

  def assert_initial_draft_pr(subject, github:)
    assert_equal ["draft_pr", 1, "PUBLISH"], [subject.state["status"], github.calls.length, subject.workflow["finish"]]
    observed = Giraffe::Control.new(config).call("action" => "observe", "id" => subject.id).fetch("run")
    assert_equal [["promote"], 1], [observed["actions"], observed["workflow_revision_id"]]
  end

  def assert_promote_and_replay(subject)
    outcome = Promotion.promote!(subject, actor: "operator", request_id: "promote-1")
    assert_equal ["accepted", 2, "DONE", "paused", 2], [outcome["status"], outcome["revision"], outcome["finish"], subject.state["status"], subject.workflow_revision_id]
    replayed = Promotion.promote!(subject, actor: "operator", request_id: "promote-1")
    assert_equal [true, 2], [replayed["replayed"], replayed["revision"]]
    assert_conflicting_promote_requests(subject)
  end

  def assert_conflicting_promote_requests(subject)
    assert_raises(Invalid) { Edit.confirm!(subject, actor: "operator", request_id: "promote-1") }
    assert_raises(Invalid) { Promotion.promote!(subject, actor: "operator", request_id: "promote-2") }
  end

  def assert_resumed_delivery(subject, github:, feedback:)
    Giraffe::Harness.new(subject, runner: Giraffe::Runners::Scripted.new({}), github: github, feedback: feedback).run
    final = Giraffe::Run.load(subject.path)
    assert_equal ["delivered", 1, true], [final.state["status"], github.calls.length, github.ci_asked.any?]
    assert_equal %w[completed] * 5, Giraffe::GraphView.new(final).snapshot.fetch("nodes").to_h { |n| [n["id"], n["status"]] }.values_at(*%w[PUBLISH CI-WATCH BOT-FEEDBACK DESC-SYNC DONE])
    assert_observed_delivered(subject.id)
  end

  def assert_observed_delivered(run_id)
    after_obs = Giraffe::Control.new(config).call("action" => "observe", "id" => run_id).fetch("run")
    assert_equal [[], "delivered", 2], [after_obs["actions"], after_obs["status"], after_obs["workflow_revision_id"]]
  end

  def assert_stale_promote_refused(subject)
    rows_before = subject.store.read_states.size
    control = Giraffe::Control.new(config)
    assert_raises(Giraffe::Error) { control.call("action" => "promote", "id" => subject.id, "revision" => subject.state["revision"] + 99, "request_id" => "22222222-2222-4222-8222-222222222222") }
    assert_equal rows_before, subject.store.read_states.size
  end

  def assert_read_only_promote_refused(subject)
    marker = Giraffe::LocalStore.sibling(subject.path, ".inspected.json").tap { |path| File.write(path, JSON.generate("read_only" => true)) }
    assert_empty Giraffe::Control.new(config).call("action" => "observe", "id" => subject.id).fetch("run")["actions"]
    assert_raises(Giraffe::Control::Refusal) { Giraffe::Control.new(config).call("action" => "promote", "id" => subject.id, "revision" => subject.state["revision"], "request_id" => "33333333-3333-4333-8333-333333333333") }
  ensure
    File.unlink(marker) if marker && File.exist?(marker)
  end

  def assert_cli_promote_refused_for_done_plan
    unfinished = Giraffe::Run.start(config.pinned(done_plan), ticket: ticket)
    _out, err, status = Open3.capture3(RbConfig.ruby, CLI, "promote", unfinished.path, "--request-id", "req-bad")
    refute status.success?
    assert_match(/already continues to Done/, err)
    assert Dir.glob(File.join(unfinished.directory, ".requests", "*")).all? { |path| File.size(path).zero? }
  end
end
