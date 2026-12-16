# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "securerandom"
require "tmpdir"
require_relative "../lib/giraffe/items"
require_relative "../lib/giraffe/items/demo"
require_relative "../lib/giraffe/control"

# Status mapping and Orca CLI validator guarantees across all six native Item statuses.
class ItemsStatusAndDecisionContractTest < Minitest::Test
  def test_maps_planned_in_progress_waiting_needs_you_done_and_canceled
    run = sample_run
    by_id = run["nodes"].to_h { |node| [node["id"], node] }
    mapper = Giraffe::Items::StatusMap.new(run: run, nodes_by_id: by_id)
    assert_equal %w[done canceled in-progress waiting needs-you planned], mapped_statuses(mapper, by_id: by_id)
  end

  def test_enforces_waiting_note_limit_and_cancel_reason_and_single_line_ask
    run = long_text_run
    by_id = run["nodes"].to_h { |node| [node["id"], node] }
    waiting = Giraffe::Items::StatusMap.new(run: run, nodes_by_id: by_id).resolve(by_id["PUBLISH"])
    canceled = Giraffe::Items::StatusMap.new(run: run, nodes_by_id: by_id).resolve(by_id["REPRODUCE"])
    assert_validator_limits(waiting: waiting, canceled: canceled, run: run, node: by_id["w-approval"])
  end

  def test_done_means_and_owner_cover_stages_and_added_gates
    run = sample_run
    done = Giraffe::Items::DoneMeans.new(run: run)
    owner = Giraffe::Items::Owner.new(run: run)
    assert_match(/candidate abcdef1/i, done.for(run["nodes"][4]))
    assert_equal %w[giraffe:builder human giraffe:engine], owner_labels(owner, nodes: run["nodes"])
  end

  private

  def mapped_statuses(mapper, by_id:)
    question = sample_run["questions"].first
    [mapper.resolve(by_id["PLAN"]).status, mapper.resolve(by_id["REPRODUCE"]).status,
     mapper.resolve(by_id["BUILD"]).status, mapper.resolve(by_id["VERIFY"]).status,
     mapper.resolve(by_id["w-approval"], question: question).status, mapper.resolve(by_id["DONE"]).status]
  end

  def owner_labels(owner, nodes:)
    [owner.for(nodes[2]), owner.for(nodes[4], question: sample_run["questions"].first), owner.for(nodes[5])]
  end

  def assert_validator_limits(waiting:, canceled:, run:, node:)
    ask = Giraffe::Items::Decision.new(run: run).for(node, status: Giraffe::Items::StatusResult.new(status: "needs-you", status_note: nil, cancel_reason: nil)).fetch("ask")
    assert_operator waiting.status_note.length, :<=, 200
    refute_empty canceled.cancel_reason
    assert_equal [true, true, false], [ask.length <= 140, ask.end_with?("?"), ask.include?("\n")]
  end

  def sample_run
    {"run_id" => SecureRandom.uuid, "revision" => 5, "status" => "running", "candidate_sha" => "abcdef1" * 6,
     "retries" => [{"trigger" => "VERIFY", "loop" => "VERIFY -> BUILD", "attempt" => 1, "reason" => "lint failed"}],
     "questions" => [{"id" => "workflow-1", "kind" => "approval", "node_id" => "w-approval", "text" => "Ship it?",
                      "candidate_sha" => "abcdef1" * 6, "diff_summary" => "1 file changed", "verification_sha256" => "a" * 64}],
     "nodes" => sample_nodes}
  end

  def sample_nodes
    [node_row("PLAN", status: "completed"),
     node_row("REPRODUCE", status: "skipped", extra: {"skip" => {"reason" => "Covered by unit tests"}, "dependencies" => ["PLAN"]}),
     node_row("BUILD", status: "active", extra: {"dependencies" => ["PLAN"], "attempts" => [{"iteration" => 1}]}),
     node_row("VERIFY", status: "failed", extra: {"reason" => "lint failed", "dependencies" => ["BUILD"], "attempts" => [{"iteration" => 1}]}),
     approval_node, node_row("DONE", status: "blocked", extra: {"dependencies" => ["PUBLISH"]})]
  end

  def approval_node
    node_row("w-approval", status: "waiting_for_answers",
                           extra: {"kind" => "approval", "name" => "Human Approval", "before" => "PUBLISH",
                                   "dependencies" => ["VERIFY"], "candidate_sha" => "abcdef1" * 6})
  end

  def node_row(id, status:, extra: {})
    {"id" => id, "status" => status, "dependencies" => [], "attempts" => [], "artifacts" => []}.merge(extra)
  end

  def long_text_run
    {"run_id" => SecureRandom.uuid, "revision" => 6, "status" => "waiting_for_answers", "candidate_sha" => "abcdef1" * 6,
     "questions" => [{"id" => "workflow-1", "kind" => "approval", "node_id" => "w-approval", "text" => "Approve\n#{'x' * 200}",
                      "candidate_sha" => "abcdef1" * 6, "diff_summary" => "x" * 180, "verification_sha256" => "a" * 64}],
     "nodes" => long_text_nodes}
  end

  def long_text_nodes
    [node_row("REPRODUCE", status: "skipped", extra: {"skip" => {"reason" => "Feature change"}}),
     node_row("w-approval", status: "waiting_for_answers", extra: {"kind" => "approval", "name" => "Human Approval", "before" => "PUBLISH"}),
     node_row("PUBLISH", status: "blocked", extra: {"blocked_reasons" => ["Waiting #{'a' * 240}"], "dependencies" => ["w-approval"]})]
  end
end

# Control project_items and decide_item validation, stale-binding refusal, and request_changes handling.
class ItemsControlDecisionRouterTest < Minitest::Test
  def setup
    @tmp = Dir.mktmpdir("giraffe-items-router-")
    @info = Giraffe::Items::Demo.new(tmp).prepare
    @control = Giraffe::Control.new(Giraffe::Config.load(info.fetch("config_path")))
  end

  def teardown = FileUtils.remove_entry(tmp)

  def test_project_items_via_control_returns_contract_envelope_and_run_item
    proj = control.call({"action" => "project_items", "id" => info.fetch("run_id")})
    assert_equal [1, info["run_id"], "waiting_for_answers", info["sha2"]],
                 [proj["schema_version"], proj["run_id"], proj["run_status"], proj["candidate_sha"]]
    assert_equal ["giraffe:#{info['run_id']}:run", "needs-you", %w[approve request_changes cancel]],
                 [proj.dig("run_item", "external_key"), proj.dig("run_item", "status"), proj["available_actions"]]
  end

  def test_decide_item_rejects_stale_revision_question_candidate_verification_and_answer_bypass
    assert_refusal("stale_revision", overrides: {"expected_revision" => info["approval_revision"] - 1})
    assert_refusal("stale_question", overrides: {"question_id" => "workflow-wrong"})
    assert_refusal("stale_candidate", overrides: {"expected_candidate_sha" => info["sha1"]})
    assert_refusal("stale_verification", overrides: {"expected_verification_sha256" => "0" * 64})
    assert_refusal("approval_requires_explicit_choice", overrides: {"choice" => "answer", "note" => "Ship it"})
  end

  def test_decide_item_request_changes_records_decision_and_keeps_publish_blocked
    result = control.call(base_payload.merge("choice" => "request_changes", "note" => "Add exclamation mark", "resume" => true))
    approval = result.dig("projection", "items").find { |item| item["node_id"] == "w-human-approval" }
    publish = result.dig("projection", "items").find { |item| item["node_id"] == "PUBLISH" }
    assert_equal [true, false, "needs-you", "waiting"], [result["ok"], result["resumed"], approval["status"], publish["status"]]
    assert_includes approval["evidence_markdown"], "Add exclamation mark"
  end

  private

  attr_reader :tmp, :info, :control

  def assert_refusal(code, overrides:)
    error = assert_raises(Giraffe::Control::Refusal) { control.call(base_payload.merge(overrides)) }
    assert_equal code, error.message
  end

  def base_payload
    {"action" => "decide_item", "run_id" => info.fetch("run_id"), "node_id" => "w-human-approval",
     "question_id" => info.fetch("question_id"), "expected_revision" => info.fetch("approval_revision"),
     "expected_candidate_sha" => info.fetch("sha2"), "expected_verification_sha256" => info.fetch("verification_sha256"),
     "choice" => "approve", "actor" => "matt", "request_id" => SecureRandom.uuid, "resume" => false}
  end
end
