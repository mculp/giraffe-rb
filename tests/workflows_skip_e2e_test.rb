# frozen_string_literal: true

require_relative "support/harness_fixture"
require_relative "../lib/giraffe/controller"
require_relative "../lib/giraffe/workflows/edit"

# End-to-end scripted delivery runs exercising declared skips and removals across all non-ending stages.
class WorkflowsSkipDeliveryE2eTest < Minitest::Test
  include HarnessFixture

  def test_skipping_investigate_reproduce_review_app_and_desc_sync_delivers_cleanly
    skips = [{"node" => "INVESTIGATE", "reason" => "Known module"}, {"node" => "REPRODUCE", "reason" => "Feature"},
             {"node" => "REVIEW-APP", "reason" => "No UI"}, {"node" => "DESC-SYNC", "reason" => "Manual PR body"}]
    run = deliver(workflow: {"finish" => "DONE", "skips" => skips})
    assert_delivered_without(run, skipped: %w[INVESTIGATE REPRODUCE REVIEW-APP DESC-SYNC], steps: %w[investigate reproduce])
    assert_skipped_manifest(run, expected: %w[INVESTIGATE REPRODUCE REVIEW-APP DESC-SYNC VALIDATE])
  end

  def test_skipping_plan_runs_build_verify_publish_and_done_cleanly
    run = deliver(workflow: {"finish" => "DONE", "skips" => [{"node" => "PLAN", "reason" => "Trivial change"}]})
    assert_delivered_without(run, skipped: %w[PLAN], steps: %w[plan])
    assert_equal %w[implement], artifact_body(run, family: "build_manifest").fetch("steps")
  end

  def test_skipping_verify_runs_publish_and_done_using_the_built_candidate
    run = deliver(workflow: {"finish" => "DONE", "skips" => [{"node" => "VERIFY", "reason" => "CI checks cover it"}]})
    assert_delivered_without(run, skipped: %w[VERIFY], steps: %w[audit spec_audit])
    assert_equal artifact_body(run, family: "build_manifest")["candidate_sha"], run.coordinator.snapshot.dig("published", "candidate_sha")
  end

  def test_removing_all_optional_stages_runs_triage_worktree_build_publish_done
    removed = %w[INVESTIGATE REPRODUCE PLAN VERIFY CI-WATCH BOT-FEEDBACK VALIDATE REVIEW-APP DESC-SYNC]
    run = deliver(workflow: {"finish" => "DONE", "removed" => removed})
    assert_equal "delivered", run.state["status"]
    assert_equal %w[TRIAGE WORKTREE BUILD PUBLISH DONE], attempt_nodes(run)
    assert_removed_rows_out_of_scope(run, removed: removed)
  end

  private

  def deliver(workflow:)
    @github = PostGitHub.new
    settings = Giraffe::Config.new(config.data.merge("workflow" => workflow), resolved: true)
    Giraffe::Run.start(settings, ticket: ticket).tap { |run| execute(run, data: post_publication_script, feedback: CleanFeedback.new) }
  end

  def attempt_nodes(run) = run.coordinator.snapshot.fetch("attempts").values.map { |attempt| attempt["node"] }.uniq

  def assert_delivered_without(run, skipped:, steps:)
    assert_equal "delivered", run.state["status"]
    assert_empty attempt_nodes(run) & skipped
    assert_empty runner.calls.map { |call| call[:step] } & steps
    assert_skipped_rows(Giraffe::GraphView.new(Giraffe::Run.load(run.path)).snapshot, skipped: skipped)
  end

  def assert_skipped_rows(snapshot, skipped:)
    skipped.each do |node|
      row = snapshot["nodes"].find { |item| item["id"] == node }
      assert_equal %w[skipped skipped], row.values_at("status", "run_state"), node
      refute_empty row["reason"].to_s, node
    end
  end

  def assert_skipped_manifest(run, expected:)
    recorded = artifact_body(run, family: "done_manifest").fetch("skipped_gates").map { |row| row["node"] }
    expected.each { |node| assert_includes recorded, node }
  end

  def assert_removed_rows_out_of_scope(run, removed:)
    nodes = Giraffe::GraphView.new(Giraffe::Run.load(run.path)).snapshot["nodes"].to_h { |row| [row["id"], row] }
    removed.each do |id|
      assert_equal ["out_of_scope", "#{id} was removed from this workflow"], nodes.fetch(id).values_at("run_state", "reason")
    end
  end

  def artifact_body(run, family:)
    record = run.coordinator.snapshot.fetch("artifacts").find { |item| item["family"] == family && item["status"] == "current" }
    JSON.parse(File.binread(File.join(run.directory, record.fetch("content_ref"))))
  end
end

# Gates placed before skipped stages still protect downstream stages, and CLI start/resume preserves skips.
class WorkflowsSkipGatesAndResumeTest < Minitest::Test
  include HarnessFixture

  def test_approval_gate_before_a_skipped_stage_still_blocks_publish_until_approved
    run = start_with_gate_before_skipped_verify
    assert_gate_parks_before_publish(run)
    approve_and_finish(run)
  end

  def test_live_edit_refuses_inserting_a_gate_before_a_skipped_stage
    run = start(workflow: {"finish" => "DONE", "skips" => [{"node" => "PUBLISH", "reason" => "Local only"}]})
    reason = Giraffe::Workflows::Edit.refusal(Giraffe::Workflows::Edit.live_view(run), kind: "approval", before: "PUBLISH")
    assert_match(/skipped by this workflow/, reason)
  end

  def test_cli_start_and_resume_preserve_declared_skips_across_a_question_pause
    cfg, ticket_file = write_cli_skip_fixture
    started = cli("start", "--config", cfg, "--ticket-file", ticket_file)
    assert_equal "waiting_for_answers", started["status"]
    answer_and_resume(started)
  end

  private

  def start_with_gate_before_skipped_verify
    gate = workflow_node("approval", before: "VERIFY", prompt: "Approve skipped-verify candidate?")
    run = start(workflow: {"finish" => "PUBLISH", "nodes" => [gate], "skips" => [{"node" => "VERIFY", "reason" => "Manual QA"}]})
    execute(run)
    run
  end

  def assert_gate_parks_before_publish(run)
    assert_equal "waiting_for_answers", run.state["status"]
    assert_equal "w-approval", run.state["questions"].first["node_id"]
    assert_raises(PrGraph::Coordinator::CoordinatorError) { run.coordinator.start("PUBLISH", worktree: File.join(run.directory, "worktree")) }
    assert_empty github.calls
  end

  def approve_and_finish(run)
    Giraffe::Controller.new(expected_revision: run.state["revision"]).change(run, command: "approve", args: [run.state["questions"].first["id"]])
    execute(Giraffe::Run.load(run.path), data: script)
    assert_equal "draft_pr", Giraffe::Run.load(run.path).state["status"]
    assert_equal 1, github.calls.size
  end

  def write_cli_skip_fixture
    data = script.merge("plan" => [{"questions" => ["Target tone?"]}, *script["plan"]])
    File.write(File.join(tmp, "script.json"), JSON.generate(data))
    File.write(File.join(tmp, "ticket.json"), JSON.generate(ticket))
    [write_skip_config, File.join(tmp, "ticket.json")]
  end

  def write_skip_config
    cfg = File.join(tmp, "config.json")
    skips = [{"node" => "INVESTIGATE", "reason" => "Known"}, {"node" => "REPRODUCE", "reason" => "Feature"}]
    File.write(cfg, JSON.generate(config.data.merge("runner" => "scripted", "script" => File.join(tmp, "script.json"),
                                                    "workflow" => {"finish" => "VERIFY", "skips" => skips})))
    cfg
  end

  def answer_and_resume(started)
    cli("answer", started["path"], started["questions"].first["id"], "Warm and direct")
    resumed = cli("resume", started["path"])
    assert_equal "verified", resumed["status"]
    assert_empty Giraffe::Run.load(started["path"]).coordinator.snapshot["attempts"].values.map { |a| a["node"] } & %w[INVESTIGATE REPRODUCE]
  end
end
