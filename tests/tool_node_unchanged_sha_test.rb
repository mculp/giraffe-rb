# frozen_string_literal: true

require "fileutils"
require "json"
require "minitest/autorun"
require "rbconfig"
require "tmpdir"
require_relative "../lib/giraffe/harness"
require_relative "../lib/giraffe/runners/scripted"
require_relative "support/core_tool_repair_fixture"
require_relative "support/publish_gate_fixture"

class ToolNodeUnchangedShaTest < Minitest::Test
  include CoreToolRepairFixture
  include PublishGateFixture

  def test_repairable_failure_with_unchanged_sha_leaves_one_current_verification
    run = start_flaky_run(fail_times: 1)
    state = run_harness(run, builds: [report_build("Draft", title: "ok"), no_edit_build])
    assert_equal "waiting_for_answers", state["status"]
    assert_equal "verified", resume_after_answer(run)["status"]
    assert_settled_after_unchanged_repair(run)
  end

  def test_repeated_failures_on_unchanged_sha_stay_bounded
    run = start_flaky_run(fail_times: 1000)
    outcome = run_until_stopped(run)
    assert_match(/exhausted its retry budget|reached max_build_attempts limit/, outcome)
    refute_match(/run is stalled/, outcome)
    assert_bounded_without_duplicates(run)
  end

  def test_changed_sha_invalidates_earlier_verification_and_reruns_checks
    run = start_flaky_run(fail_times: 1)
    assert_equal "verified", run_with_changed_sha(run)["status"]
    assert_changed_sha_rechecked(run)
  end

  def test_publish_gate_failure_with_unchanged_sha_does_not_stall
    run = start_flaky_run(fail_times: 1, before: "PUBLISH")
    run_publish(run, builds: [report_build("Draft", title: "ok"), no_edit_build])
    answer_question(run)
    assert_equal "draft_pr", run_publish(run, builds: [no_edit_build])["status"]
    assert_equal [["VERIFY"], 2], [current_verification_nodes(run), tool_attempts]
  end

  def test_passed_tool_is_not_rerun_on_resume_without_newer_upstream_attempt
    run = start_flaky_run(fail_times: 0)
    assert_equal "verified", run_harness(run, builds: [report_build("Draft", title: "ok")])["status"]
    assert_equal "verified", run_harness(Giraffe::Run.load(run.path), builds: [])["status"]
    assert_equal 1, tool_attempts
  end

  private

  def answer_question(run)
    run.answer(run.state.fetch("questions").first.fetch("id"), text: "Environmental failure; recheck.")
  end

  def resume_after_answer(run)
    answer_question(run)
    run_harness(run, builds: [no_edit_build])
  end

  def run_with_changed_sha(run)
    fixed = report_build("Fixed", title: "better")
    state = run_harness(run, builds: [report_build("Draft", title: "ok"), fixed])
    return state unless state["status"] == "waiting_for_answers"

    answer_question(run)
    run_harness(run, builds: [fixed])
  end

  def run_until_stopped(run)
    state = run_harness(run, builds: [report_build("Draft", title: "ok"), no_edit_build])
    state = resume_after_answer(run) while state["status"] == "waiting_for_answers"
    state["status"]
  rescue Giraffe::Error => error
    error.message
  end

  def assert_bounded_without_duplicates(run)
    assert_operator tool_attempts, :<=, 9
    assert_no_duplicate_failures(run)
  end

  def assert_changed_sha_rechecked(run)
    assert_equal ["VERIFY"], current_verification_nodes(run)
    assert_equal 2, tool_attempts
    shas = run.coordinator.snapshot.fetch("artifacts").select { |a| a["family"] == "build_manifest" }.map { |a| a["candidate_sha"] }
    assert_equal 2, shas.uniq.size
  end

  def assert_no_duplicate_failures(run)
    keys = verifications(run).map { |a| [a["node"], a["artifact_id"]] }
    assert_equal keys.uniq, keys
  end

  def assert_settled_after_unchanged_repair(run)
    assert_equal ["VERIFY"], current_verification_nodes(run)
    assert_equal 2, tool_attempts
    assert_stale_failure_invalidated(run)
  end

  def no_edit_build = {"output" => {"questions" => [], "summary" => "No further edit needed"}, "writes" => {}}

  def marker = File.join(root, "attempts")

  def tool_attempts = File.exist?(marker) ? File.read(marker).length : 0

  def flaky_tool(fail_times)
    script = "require 'json'; m = #{marker.inspect}; File.write(m, 'x', mode: 'a'); " \
             "puts JSON.generate('pass' => File.read(m).length > #{fail_times})"
    {"Flaky" => {"version" => "1.0.0", "role" => "check", "argv" => [RbConfig.ruby, "-e", script, "--"],
                 "inputs" => [], "outputs" => %w[pass], "capabilities" => {"network" => false, "writes" => false},
                 "limits" => {"timeout_seconds" => 60, "max_output_bytes" => 20_000}}}
  end

  def start_flaky_run(fail_times:, before: "VERIFY")
    node = {"id" => "w-flaky", "name" => "Flaky", "kind" => "tool", "tool" => "Flaky", "inputs" => {}, "after" => [], "before" => before}
    config = config_for(fixture_repo, tools: flaky_tool(fail_times), nodes: [node], finish: before == "PUBLISH" ? "PUBLISH" : "VERIFY")
    Giraffe::Run.start(config, ticket: TICKET)
  end

  def verifications(run) = run.coordinator.snapshot.fetch("artifacts").select { |a| a["family"] == "verification" }

  def current_verification_nodes(run)
    sha = run.coordinator.snapshot.fetch("artifacts").select { |a| a["family"] == "build_manifest" }.last["candidate_sha"]
    verifications(run).select { |a| a["status"] == "current" && a["candidate_sha"] == sha }.map { |a| a["node"] }
  end

  def assert_stale_failure_invalidated(run)
    stale = verifications(run).select { |a| a["node"] == "w-flaky" && a["status"] != "current" }
    refute_empty stale
  end
end
