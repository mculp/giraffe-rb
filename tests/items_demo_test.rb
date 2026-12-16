# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "open3"
require "rbconfig"
require "securerandom"
require "tmpdir"
require_relative "../lib/giraffe/items/demo"

# End-to-end verification of the real local bin/giraffe scripted demo, CLI items replay, and Control approval.
class ItemsDemoEndToEndTest < Minitest::Test
  BIN = Giraffe::Items::Demo::BIN

  def setup
    @tmp = Dir.mktmpdir("giraffe-items-demo-test-")
    @info = Giraffe::Items::Demo.new(tmp).prepare
  end

  def teardown = FileUtils.remove_entry(tmp)

  def test_cli_items_at_sha1_failure_revision_projects_failed_verify_and_queued_build_repair
    proj = run_cli("items", info["run_id"], "--runs-dir", info["runs_dir"], "--at-revision", info["sha1_failure_revision"].to_s)
    verify = item_for(proj, node_id: "VERIFY")
    build = item_for(proj, node_id: "BUILD")
    assert_equal ["waiting", info["sha1"], 1, "waiting"], [verify["status"], verify["candidate_sha"], verify["attempt_count"], build["status"]]
    assert_snapshot_files_exist(verify)
  end

  def test_cli_items_at_approval_revision_projects_stale_sha1_verified_sha2_and_needs_you_gate
    proj = run_cli("items", info["run_id"], "--config", info["config_path"], "--at-revision", info["approval_revision"].to_s)
    assert_repaired_verify(item_for(proj, node_id: "VERIFY"))
    assert_approval_item(item_for(proj, node_id: "w-human-approval"))
    assert_equal ["canceled", "waiting"], [item_for(proj, node_id: "REPRODUCE")["status"], item_for(proj, node_id: "PUBLISH")["status"]]
  end

  def test_control_decide_item_approve_with_resume_publishes_verified_sha2_and_completes_items
    result = run_control(approve_payload, extra_path: info["gh_bin_dir"])
    proj = result.fetch("projection")
    assert_equal [true, true, "draft_pr", "done"], [result["ok"], result["resumed"], proj["run_status"], proj.dig("run_item", "status")]
    assert_equal ["done", "done", info["sha2"]],
                 [item_for(proj, node_id: "w-human-approval")["status"], item_for(proj, node_id: "PUBLISH")["status"], item_for(proj, node_id: "PUBLISH")["candidate_sha"]]
  end

  def test_demo_verify_entrypoint_passes_end_to_end
    dir = File.join(tmp, "verify-sub")
    out = Giraffe::Items::Demo.new(dir).verify
    assert_equal ["waiting", "needs-you", "stale_candidate", "approval_requires_explicit_choice", "draft_pr", "done"],
                 [out.dig("rev_a_verify", "status"), out.dig("rev_b_approval", "status"), out.dig("guards", "stale_candidate"),
                  out.dig("guards", "answer_bypass"), out["final_status"], out.dig("final_publish", "status")]
  end

  private

  attr_reader :tmp, :info

  def item_for(proj, node_id:) = proj.fetch("items").find { |item| item["node_id"] == node_id }

  def assert_snapshot_files_exist(item)
    refute_empty item["evidence_files"]
    assert item["evidence_files"].all? { |path| File.file?(path) }
    assert_includes item["evidence_markdown"], "Repair edge"
  end

  def assert_repaired_verify(verify)
    assert_equal ["done", 2, info["sha2"], info["verification_sha256"]],
                 [verify["status"], verify["attempt_count"], verify["candidate_sha"], verify["artifact_digest"]]
    assert_equal [true, false], verify["artifacts"].map { |a| a["stale"] }
    assert verify["artifacts"].all? { |a| a["integrity"] == "verified" && File.file?(a["snapshot_path"]) }
  end

  def assert_approval_item(gate)
    decision = gate.fetch("decision")
    assert_equal ["needs-you", "human", 1, info["sha2"], info["verification_sha256"]],
                 [gate["status"], gate["owner"], decision["recommended"], decision.dig("binding", "candidate_sha"), decision.dig("binding", "verification_sha256")]
    assert_equal %w[approve request_changes], decision["options"].map { |opt| opt["id"] }
  end

  def approve_payload
    {"action" => "decide_item", "run_id" => info["run_id"], "node_id" => "w-human-approval",
     "question_id" => info["question_id"], "expected_revision" => info["approval_revision"],
     "expected_candidate_sha" => info["sha2"], "expected_verification_sha256" => info["verification_sha256"],
     "choice" => "approve", "actor" => "matt", "request_id" => SecureRandom.uuid, "resume" => true}
  end

  def run_cli(*args)
    out, err, status = Open3.capture3(RbConfig.ruby, BIN, *args)
    assert status.success?, "bin/giraffe #{args.join(' ')} failed: #{err}"
    JSON.parse(out)
  end

  def run_control(payload, extra_path:)
    env = {"PATH" => "#{extra_path}:#{ENV.fetch('PATH', '')}"}
    out, err, status = Open3.capture3(env, RbConfig.ruby, BIN, "control", "--config", info["config_path"], stdin_data: JSON.generate(payload))
    assert status.success?, "bin/giraffe control failed: #{err}"
    JSON.parse(out)
  end
end
