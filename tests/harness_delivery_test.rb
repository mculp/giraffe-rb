# frozen_string_literal: true

require_relative "support/harness_fixture"

class HarnessDeliveryGatesTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_a_delivery_workflow_runs_every_post_publication_gate_once_and_records_what_it_skipped
    feedback, run = delivery_gates_read_feedback
    skipped = assert_skipped(run)
    candidate, ci = delivery_gates_assert_node(skipped: skipped, run: run)
    delivery_gates_assert_candidate_sha(candidate: candidate, ci: ci, run: run)
    assert_feedback(run: run, feedback: feedback)
  end

  def test_done_delivers_without_the_ci_and_feedback_checks_of_removed_stages
    run = run_without(%w[CI-WATCH BOT-FEEDBACK])
    assert_equal "delivered", run.state["status"]
    assert_empty run.coordinator.snapshot["artifacts"].select { |artifact| %w[ci_result bot_feedback].include?(artifact["family"]) }
  end

  private def run_without(removed)
    @github = PostGitHub.new
    settings = Giraffe::Config.new(config.data.merge("workflow" => {"finish" => "DONE", "removed" => removed}), resolved: true)
    Giraffe::Run.start(settings, ticket: ticket).tap { |run| execute(run, data: post_publication_script, feedback: CleanFeedback.new) }
  end

  private def delivery_gates_read_feedback
    @github, feedback = PostGitHub.new, CleanFeedback.new
    settings = Giraffe::Config.new(config.data.except("workflow"), resolved: true)
    run = Giraffe::Run.start(settings, ticket: ticket)
    execute(run, data: post_publication_script, feedback: feedback)
    [feedback, run]
  end

  private def assert_skipped(run)
    assert_equal "delivered", run.state["status"]
    nodes = Giraffe::GraphView.new(Giraffe::Run.load(run.path)).snapshot.fetch("nodes").to_h { |node| [node["id"], node["status"]] }
    %w[PUBLISH CI-WATCH BOT-FEEDBACK DESC-SYNC DONE].each { |id| assert_equal "completed", nodes[id], id }
    refute_equal "completed", nodes["VALIDATE"]
    skipped = run.state["runtime"]["skipped_steps"]
  end

  private def delivery_gates_assert_node(skipped:, run:)
    assert_equal ["no proof command named", "ui not required"], [skipped["VALIDATE"]["reason"], skipped["REVIEW-APP"]["reason"]]
    assert_empty run.coordinator.snapshot["attempts"].values.select { |attempt| %w[VALIDATE REVIEW-APP].include?(attempt["node"]) }
    candidate = run.coordinator.snapshot["published"]["candidate_sha"]
    ci = run.coordinator.snapshot["artifacts"].find { |artifact| artifact["family"] == "ci_result" }
    [candidate, ci]
  end

  private def delivery_gates_assert_candidate_sha(candidate:, ci:, run:)
    assert_equal candidate, ci["candidate_sha"], "a CI result is bound to the head it ran on"
    done = run.coordinator.snapshot["artifacts"].find { |artifact| artifact["family"] == "done_manifest" }
    assert_equal candidate, done["candidate_sha"]
    assert_empty github.edits
    assert_equal 1, runner.calls.count { |call| call[:step] == "pr_body" }, "Publish is the only description generation for an unchanged diff"
  end

  private def assert_feedback(run:, feedback:)
    execute(Giraffe::Run.load(run.path), data: {}, feedback: feedback)
    assert_empty github.edits, "a rerun does not edit the unchanged description"
    assert_equal 1, github.calls.length
    assert_empty feedback.replies, "clean feedback is never answered"
  end
end

class HarnessRedCiTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_a_red_ci_result_goes_back_to_build_with_the_failing_check_as_evidence
    feedback, original_reconcile_ci = read_feedback_for_red_ci_result_goes
    change = method(:historical_rerun)
    github.define_singleton_method(:reconcile_ci) { |**args| change.call(original_reconcile_ci.call(**args)) }
    assert_feedback_for_red_ci_result_goes(feedback)
  end

  private def historical_rerun(result)
    old = result["checks"].first.merge("logical_id" => "check:github:rerun", "run_id" => "check-run:2")
    new = old.merge("state" => "passed", "run_id" => "check-run:3", "attempt" => 2, "supersedes_run_id" => "check-run:2")
    result.merge("checks" => result["checks"] + [old, new], "authoritative_run_ids" => %w[check-run:1 check-run:3])
  end

  private def assert_feedback_for_red_ci_result_goes(feedback)
    run, snapshot, watch = red_ci_assert_snapshot(feedback)
    edge = red_ci_assert_failure_id(snapshot: snapshot, watch: watch, run: run)
    red_ci_assert_failure_queue(snapshot: snapshot, edge: edge)
  end

  private def read_feedback_for_red_ci_result_goes
    @github, feedback = PostGitHub.new, CleanFeedback.new
    github.ci = ["failed"]
    original_reconcile_ci = github.method(:reconcile_ci)
    [feedback, original_reconcile_ci]
  end

  private def red_ci_assert_snapshot(feedback)
    run = start(workflow: {"finish" => "DONE"})
    # The script holds no second BUILD, so the run stops there, after the red edge was taken.
    assert_raises(StandardError) { execute(run, data: post_publication_script, feedback: feedback) }
    snapshot = Giraffe::Run.load(run.path).coordinator.snapshot
    watch = snapshot["attempts"].values.find { |attempt| attempt["node"] == "CI-WATCH" }
    [run, snapshot, watch]
  end

  private def red_ci_assert_failure_id(snapshot:, watch:, run:)
    assert_equal "failed", snapshot.dig("manifests", watch["attempt_id"], "result", "state")
    assert_equal 1, snapshot.dig("failure_queue", "findings").length
    assert_match(/\Aci-watch:/, snapshot.dig("failure_queue", "findings").first["failure_id"])
    observed = cli("observe", run.id, "--runs-dir", run.config["runs_dir"]).fetch("run")
    edge = observed["events"].find { |event| event["e"] == "edge" && event["from"] == "CI-WATCH" }
  end

  private def red_ci_assert_failure_queue(snapshot:, edge:)
    assert_equal ["CI failed: check:github:ci", snapshot.dig("failure_queue", "findings", 0, "failure_id")],
                 edge.values_at("reason", "finding_id")
    assert_empty github.edits, "nothing after a red CI result was done"
  end
end

class HarnessDeliveryRedactionTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_orca_activity_shows_proof_failure_metadata_without_the_command_output
    run = assert_orca_activity_shows
    assert_finding_id(run)
  end

  private def assert_orca_activity_shows
    @github, feedback = PostGitHub.new, CleanFeedback.new
    proof = [RbConfig.ruby, "-e", "warn 'private output from the proof command'; exit 9"]
    run = start(workflow: {"finish" => "DONE"}, proof_command: proof)
    assert_raises(Giraffe::Error) { execute(run, data: post_publication_script, feedback: feedback) }
    run
  end

  private def assert_finding_id(run)
    raw = run.events.find { |event| event["e"] == "edge" && event["from"] == "VALIDATE" }
    assert_includes raw.fetch("reason"), "private output from the proof command"
    observed = cli("observe", run.id, "--runs-dir", run.config["runs_dir"]).fetch("run")
    edge = observed["events"].find { |event| event["e"] == "edge" && event["from"] == "VALIDATE" }
    assert_equal ["The proof command failed (exit 9)", raw["finding_id"]], edge.values_at("reason", "finding_id")
  end

  def test_a_pull_request_that_is_not_the_candidate_stops_a_step_before_any_outside_action
    feedback, error = assert_feedback_for_pull_request_not_candidate
    delivery_redaction_assert_error(error: error, feedback: feedback)
  end

  private def assert_feedback_for_pull_request_not_candidate
    @github, feedback = PostGitHub.new, CleanFeedback.new
    run = start(workflow: {"finish" => "DONE"})
    # Publish reads the pull request back only on recovery, so only the steps after it see the moved head.
    github.now = {"head_sha" => "f" * 40}
    error = assert_raises(Giraffe::Error) { execute(run, data: post_publication_script, feedback: feedback) }
    [feedback, error]
  end

  private def delivery_redaction_assert_error(error:, feedback:)
    assert_match(/not the candidate|stopped before any outside action/, error.message)
    assert_empty github.ci_asked
    assert_empty github.edits
    assert_empty feedback.replies
  end
end

class HarnessDeliveryContinuationTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_a_run_that_stops_at_a_draft_ends_as_draft_pr_and_reads_as_intentionally_ended
    feedback, run = assert_feedback_for_run_stops_at_draft
    %w[CI-WATCH BOT-FEEDBACK VALIDATE REVIEW-APP DESC-SYNC DONE].each do |node|
      assert_run_state_for_run_stops_at_draft(run: run, node: node)
    end
    assert_feedback_for_run_stops_at_draft_2(feedback: feedback, run: run)
  end

  private def assert_run_state_for_run_stops_at_draft(run:, node:)
    row = graph_row(run, node: node)
    assert_equal "out_of_scope", row["run_state"], node
    assert_match(/finish at draft/, row["reason"], node)
  end

  private def assert_feedback_for_run_stops_at_draft
    @github, feedback = PostGitHub.new, CleanFeedback.new
    run = start(workflow: {"finish" => "PUBLISH"})
    execute(run, data: post_publication_script, feedback: feedback)
    assert_equal "draft_pr", run.state["status"]
    [feedback, run]
  end

  private def assert_feedback_for_run_stops_at_draft_2(feedback:, run:)
    assert_empty github.ci_asked
    assert_empty github.edits
    assert_empty feedback.replies
    assert_empty post_attempt_order(run)
  end

  def test_a_continuing_run_with_a_recorded_draft_is_unfinished_and_runs_the_later_steps_in_order
    feedback, review_app, run = assert_feedback_for_continuing_run_recorded_draft
    resumed = delivery_continuation_assert_nodes(run)
    delivery_continuation_assert_resumed(resumed: resumed, feedback: feedback, review_app: review_app)
    assert_resumed_for_continuing_run_recorded_draft(resumed)
  end

  private def assert_feedback_for_continuing_run_recorded_draft
    @github, feedback, review_app = PostGitHub.new, CleanFeedback.new, CountingReviewApp.new
    run = start(workflow: {"finish" => "DONE"})
    crash_as_attempt_finishes(run, node: "CI-WATCH")
    assert_raises(Crash) { execute(run, data: post_publication_script, feedback: feedback, review_app: review_app) }
    [feedback, review_app, run]
  end

  private def delivery_continuation_assert_nodes(run)
    interrupted = Giraffe::GraphView.new(Giraffe::Run.load(run.path)).snapshot
    assert_equal "completed", interrupted["nodes"].find { |node| node["id"] == "PUBLISH" }["status"]
    refute_equal "completed", interrupted["nodes"].find { |node| node["id"] == "DONE" }["status"]
    refute_includes %w[draft_pr delivered], Giraffe::Run.load(run.path).state["status"], "a draft alone does not finish a delivery run"
    resumed = Giraffe::Run.load(run.path)
  end

  private def delivery_continuation_assert_resumed(resumed:, feedback:, review_app:)
    execute(resumed, data: post_publication_script, feedback: feedback, review_app: review_app)
    assert_equal "delivered", resumed.state["status"]
    assert_equal %w[CI-WATCH BOT-FEEDBACK DESC-SYNC DONE], post_attempt_order(resumed)
    assert_empty review_app.deployments
    assert_empty review_app.seeds
  end

  private def assert_resumed_for_continuing_run_recorded_draft(resumed)
    skipped = resumed.state["runtime"]["skipped_steps"]
    assert_equal({"VALIDATE" => "no proof command named", "REVIEW-APP" => "ui not required", "INVESTIGATE" => "PLAN researches the repository itself"},
                 skipped.transform_values { |row| row["reason"] })
    %w[INVESTIGATE VALIDATE REVIEW-APP].each { |node| assert_equal "skipped", graph_row(resumed, node: node)["run_state"], node }
  end
end

class HarnessCiRepairTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_red_ci_returns_to_build_and_a_green_result_on_the_new_head_completes_with_the_old_results_stale
    run, snapshot = assert_snapshot_for_red_ci_returns_build_2
    assert_snapshot_for_red_ci_returns_build_3(snapshot: snapshot, run: run)
  end

  private def assert_snapshot_for_red_ci_returns_build_2
    feedback, run = read_feedback_for_red_ci_returns_build
    snapshot, builds = assert_snapshot_for_red_ci_returns_build(run: run, feedback: feedback)
    ci_repair_assert_attempt_id(builds: builds, run: run, snapshot: snapshot)
    [run, snapshot]
  end

  private def assert_snapshot_for_red_ci_returns_build_3(snapshot:, run:)
    old_head, new_head, results = assert_candidate_sha_for_red_ci_returns_build(snapshot)
    assert_candidate_sha_with_status(results: results, old_head: old_head, snapshot: snapshot, new_head: new_head)
    assert_old_head(run: run, old_head: old_head)
  end

  private def read_feedback_for_red_ci_returns_build
    @github, feedback = PostGitHub.new, CleanFeedback.new
    github.ci = %w[failed passed]
    gate = workflow_node("check", before: "BUILD", check: "Before Build")
    run = start(workflow: {"finish" => "DONE", "nodes" => [gate]}, workflow_checks: {"Before Build" => ["true"]})
    [feedback, run]
  end

  private def assert_snapshot_for_red_ci_returns_build(run:, feedback:)
    execute(run, data: red_then_green_script, feedback: feedback)
    assert_equal "delivered", run.state["status"]
    snapshot = run.coordinator.snapshot
    builds = snapshot["attempts"].values.select { |attempt| attempt["node"] == "BUILD" }
    [snapshot, builds]
  end

  private def ci_repair_assert_attempt_id(builds:, run:, snapshot:)
    assert_equal 2, builds.length, "the red result reopened BUILD"
    assert_equal %w[superseded completed], graph_row(run, node: "w-check")["attempts"].map { |attempt| attempt["state"] }
    watches = snapshot["attempts"].values.select { |attempt| attempt["node"] == "CI-WATCH" }
    assert_equal ["failed", "completed"], watches.sort_by { |attempt| attempt["start_seq"] }.map { |attempt| snapshot.dig("manifests", attempt["attempt_id"], "result", "state") }
    assert_equal 2, github.ci_asked.uniq.length, "CI was read for the old head and then for the new one"
  end

  private def assert_candidate_sha_for_red_ci_returns_build(snapshot)
    old_head, new_head = github.ci_asked.first, snapshot["published"]["candidate_sha"]
    refute_equal old_head, new_head
    results = snapshot["artifacts"].select { |artifact| artifact["family"] == "ci_result" }
    assert_equal [new_head], results.select { |artifact| artifact["status"] == "current" }.map { |artifact| artifact["candidate_sha"] }
    [old_head, new_head, results]
  end

  private def assert_candidate_sha_with_status(results:, old_head:, snapshot:, new_head:)
    results.select { |artifact| artifact["candidate_sha"] == old_head }.each do |artifact|
      assert_includes %w[invalidated superseded], artifact["status"], "the old head's result is not evidence for the new head"
    end
    done = snapshot["artifacts"].find { |artifact| artifact["family"] == "done_manifest" && artifact["status"] == "current" }
    assert_equal new_head, done["candidate_sha"]
  end

  private def assert_old_head(run:, old_head:)
    assert_raises(PrGraph::Coordinator::CoordinatorError) { run.coordinator.verify_done(old_head) }
    assert_equal 1, github.edits.length, "the description was edited once, for the head that reached it"
  end

  def test_a_post_publication_repair_resumes_with_its_recorded_dirty_edits
    feedback, data = read_feedback_for_post_publication_repair_resumes
    runner, run = ci_repair_assert_runner(data: data, feedback: feedback)
    resumed = assert_unit_key(run)
    assert_resumed_for_post_publication_repair_resumes(resumed: resumed, runner: runner, feedback: feedback)
  end

  private def read_feedback_for_post_publication_repair_resumes
    @github, feedback = PostGitHub.new, CleanFeedback.new
    github.ci = %w[failed passed]
    data = red_then_green_script
    data["build"].insert(1, {"output" => {"questions" => ["Keep the repair note?"]}, "writes" => {"repair.txt" => "Repair in progress\n"}})
    [feedback, data]
  end

  private def ci_repair_assert_runner(data:, feedback:)
    runner = Giraffe::Runners::Scripted.new(data)
    run = start(workflow: {"finish" => "DONE"})

    execute(run, data: runner, feedback: feedback)
    assert_equal "waiting_for_answers", run.state["status"]
    [runner, run]
  end

  private def assert_unit_key(run)
    interruption = run.state.dig("runtime", "interruptions").values.fetch(0)
    assert interruption.fetch("unit_key").end_with?(":post-publication-fix")
    assert_equal ["open", ["repair.txt"]], interruption.values_at("status", "untracked")

    run.answer(run.state["questions"].first.fetch("id"), text: "Keep it.")
    resumed = Giraffe::Run.load(run.path)
  end

  private def assert_resumed_for_post_publication_repair_resumes(resumed:, runner:, feedback:)
    execute(resumed, data: runner, feedback: feedback)
    assert_equal "delivered", resumed.state["status"]
    assert_equal ["resolved", "kept"], resumed.state.dig("runtime", "interruptions").values.fetch(0).values_at("status", "action")
    assert_includes runner.calls.select { |call| call[:step] == "build" }.last.fetch(:prompt), "interrupted_edits"
    assert_equal "Repair in progress", git.call(File.join(resumed.directory, "worktree"), "show", "HEAD:repair.txt")
  end
end

class HarnessDoneRefreshTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_done_releases_an_open_attempt_and_refreshes_ci_after_a_green_rerun
    feedback, original_reconcile_ci = read_feedback_for_done_releases_open_attempt
    change = method(:green_rerun)
    github.define_singleton_method(:reconcile_ci) { |**args| change.call(original_reconcile_ci.call(**args)) }
    assert_feedback_for_done_releases_open_attempt(feedback)
  end

  private def green_rerun(result)
    return result if github.ci_asked.length < 4
    first = result.fetch("checks").first
    rerun = first.merge("run_id" => "check-run:2", "attempt" => 2, "revision" => "b" * 64, "supersedes_run_id" => first["run_id"])
    result.merge("checks" => [first, rerun], "authoritative_run_ids" => [rerun["run_id"]])
  end

  private def assert_feedback_for_done_releases_open_attempt(feedback)
    run, original_emit = read_original_emit
    assert_original_emit(run: run, original_emit: original_emit, feedback: feedback)
    resumed = assert_authoritative_run_ids(run: run, feedback: feedback)
    assert_stale(resumed)
  end

  private def read_feedback_for_done_releases_open_attempt
    @github, feedback = PostGitHub.new, CleanFeedback.new
    original_reconcile_ci = github.method(:reconcile_ci)
    [feedback, original_reconcile_ci]
  end

  private def read_original_emit
    run = start(workflow: {"finish" => "DONE"})
    original_emit = run.store.event_log.method(:emit)
    [run, original_emit]
  end

  private def assert_original_emit(run:, original_emit:, feedback:)
    run.store.event_log.define_singleton_method(:emit) do |path, payload:, **options|
      raise Crash if payload["label"] == "Delivery gate changed"
      original_emit.call(path, payload: payload, **options)
    end
    assert_raises(Crash) { execute(run, data: post_publication_script, feedback: feedback) }
  end

  private def assert_authoritative_run_ids(run:, feedback:)
    resumed = Giraffe::Run.load(run.path)
    execute(resumed, data: {}, feedback: feedback)
    assert_equal "delivered", resumed.state["status"]
    assert_equal ["check-run:2"], kept_artifact(resumed, family: "ci_result")["authoritative_run_ids"]
    resumed
  end

  private def assert_stale(resumed)
    assert_equal %w[deferred completed], completed_states(resumed, node: "DONE")
    assert_equal %w[completed completed], completed_states(resumed, node: "CI-WATCH")
    assert_equal [true, false], graph_row(resumed, node: "DONE")["artifacts"].map { |artifact| artifact["stale"] }
    assert_equal 1, resumed.events.count { |event| event["e"] == "done" }
  end
end

class HarnessDeliveryReplayTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_a_replay_after_an_interrupted_step_repeats_no_outside_effect_and_only_appends_history
    feedback, run, before = assert_feedback_for_replay_interrupted_step_repeats_2
    assert_feedback_for_replay_interrupted_step_repeats_3(run: run, feedback: feedback, before: before)
  end

  private def assert_feedback_for_replay_interrupted_step_repeats_3(run:, feedback:, before:)
    reads_after_delivery, runner = assert_reads_after_delivery_for_replay_interrupted_step_repeats(run: run, feedback: feedback)
    2.times do
      delivery_replay_assert_runner(run: run, runner: runner, feedback: feedback)
    end
    assert_before_for_replay_interrupted_step_repeats_2(run: run, before: before, reads_after_delivery: reads_after_delivery, feedback: feedback)
  end

  private def delivery_replay_assert_runner(run:, runner:, feedback:)
    resumed = Giraffe::Run.load(run.path)
    execute(resumed, data: runner, feedback: feedback)
    assert_equal "delivered", resumed.state["status"]
  end

  private def assert_feedback_for_replay_interrupted_step_repeats_2
    feedback, run, data = read_feedback_for_replay_interrupted_step_repeats
    assert_feedback_for_replay_interrupted_step_repeats(data: data, run: run, feedback: feedback)
    before = delivery_replay_assert_before(data: data, run: run)
    [feedback, run, before]
  end

  private def assert_reads_after_delivery_for_replay_interrupted_step_repeats(run:, feedback:)
    reads_after_delivery = assert_reads_after_delivery(run: run, feedback: feedback)
    runner = self.runner
    [reads_after_delivery, runner]
  end

  private def assert_before_for_replay_interrupted_step_repeats_2(run:, before:, reads_after_delivery:, feedback:)
    assert_before_for_replay_interrupted_step_repeats(run: run, before: before, reads_after_delivery: reads_after_delivery)
    assert_empty feedback.replies
  end

  private def read_feedback_for_replay_interrupted_step_repeats
    @github, feedback = PostGitHub.new, CleanFeedback.new
    github.ci = %w[failed passed]
    run = start(workflow: {"finish" => "DONE"})
    data = red_then_green_script
    [feedback, run, data]
  end

  private def assert_feedback_for_replay_interrupted_step_repeats(data:, run:, feedback:)
    data["pr_body"][2] = data["pr_body"][0].merge("body" => "Summary on the repaired candidate.")
    created = Giraffe::PullRequestSummary.wrap(data["pr_body"][0].fetch("body"))
    github.body = "Human intro\r\n\r\n#{created}\n\nHuman follow-up"
    crash_as_artifact_is_put(run, family: "description")
    assert_raises(Crash) { execute(run, data: data, feedback: feedback) }
  end

  private def delivery_replay_assert_before(data:, run:)
    assert_equal 1, github.edits.length, "the edit was made before the interruption"
    summary = Giraffe::PullRequestSummary.wrap(data["pr_body"][2].fetch("body"))
    assert_equal "Human intro\r\n\r\n#{summary}\n\nHuman follow-up", github.body
    before = File.readlines(run.path)
  end

  private def assert_reads_after_delivery(run:, feedback:)
    resumed = Giraffe::Run.load(run.path)
    execute(resumed, data: {}, feedback: feedback)
    assert_equal "delivered", resumed.state["status"]
    reads_after_delivery = github.ci_asked.length
  end

  private def assert_before_for_replay_interrupted_step_repeats(run:, before:, reads_after_delivery:)
    after = File.readlines(run.path)
    assert_equal before, after.first(before.length), "recovery only appends to the history"
    assert_equal 1, github.edits.length, "the description is not edited again"
    assert_equal 2, github.calls.length, "Publish pushed the repaired candidate to the original draft"
    assert_equal reads_after_delivery, github.ci_asked.length, "reruns after delivery do not poll CI again"
  end
end

class HarnessPullRequestDriftTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_a_pull_request_that_is_closed_replaced_or_moved_blocks_every_outside_effect_and_records_why
    feedback, review_app, run = read_feedback_for_pull_request_closed_replaced
    [{"head_sha" => "f" * 40}, {"state" => "closed"}, {"id" => "pr-2"}].each do |now|
      assert_pr_mismatch(now: now, run: run, feedback: feedback, review_app: review_app)
    end
    assert_feedback_for_pull_request_closed_replaced(feedback: feedback, review_app: review_app, run: run)
  end

  private def assert_pr_mismatch(now:, run:, feedback:, review_app:)
    mismatch = assert_problems(now: now, run: run, feedback: feedback, review_app: review_app)
    assert_pr_mismatch_for_assert_pr_mismatch(now: now, mismatch: mismatch, run: run)
  end

  private def assert_problems(now:, run:, feedback:, review_app:)
    github.now = now
    assert_raises(Giraffe::Error, now.inspect) { execute(Giraffe::Run.load(run.path), data: post_publication_script, feedback: feedback, review_app: review_app) }
    mismatch = Giraffe::Run.load(run.path).state["runtime"]["mismatches"]["CI-WATCH"]
    refute_empty mismatch["problems"], now.inspect
    mismatch
  end

  private def assert_pr_mismatch_for_assert_pr_mismatch(now:, mismatch:, run:)
    assert_equal now["head_sha"], mismatch["live_head_sha"] if now["head_sha"]
    observed = cli("observe", run.id, "--runs-dir", run.config["runs_dir"]).fetch("run")
    assert_equal mismatch["problems"], observed.dig("pr_mismatch", "problems")
  end

  private def read_feedback_for_pull_request_closed_replaced
    @github, feedback, review_app = PostGitHub.new, CleanFeedback.new, CountingReviewApp.new
    run = start(workflow: {"finish" => "DONE"})
    [feedback, review_app, run]
  end

  private def assert_feedback_for_pull_request_closed_replaced(feedback:, review_app:, run:)
    assert_empty github.ci_asked
    assert_empty github.edits
    assert_empty feedback.replies
    assert_empty review_app.deployments
    refute_equal "delivered", Giraffe::Run.load(run.path).state["status"]
  end
end

class HarnessAutomatedFeedbackTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_done_refreshes_feedback_when_a_bot_posts_after_the_first_read
    feedback, run, data = read_feedback_for_done_refreshes_feedback_when
    assert_completed(run: run, data: data, feedback: feedback)
  end

  private def read_feedback_for_done_refreshes_feedback_when
    @github = PostGitHub.new
    feedback = PrGraph::GitHubFeedback.new(runner: LateFeedbackTransport.new(github))
    run = start(workflow: {"finish" => "DONE"})
    data = post_publication_script.merge("bot_feedback" => [{"questions" => [], "decision" => "not_actionable", "reason" => "A status notification"}])
    [feedback, run, data]
  end

  private def assert_completed(run:, data:, feedback:)
    execute(run, data: data, feedback: feedback)
    assert_equal "delivered", run.state["status"]
    assert_equal [["issue_comment:late-comment", "not_actionable"]], kept_artifact(run, family: "bot_feedback")["ledger"].map { |entry| entry.values_at("feedback_id", "decision") }
    assert_equal %w[completed completed], completed_states(run, node: "BOT-FEEDBACK")
    assert_equal ["completed"], completed_states(run, node: "DONE")
  end

  def test_a_reply_to_fixed_automated_feedback_is_made_once_across_an_interruption
    transport, feedback, run = read_transport
    assert_feedback_for_reply_fixed_automated_feedback(run: run, feedback: feedback)
    prepare_transport(transport: transport, run: run, feedback: feedback)
  end

  private def assert_feedback_for_reply_fixed_automated_feedback(run:, feedback:)
    data = prepare_reply_fixed_automated
    judge = lambda do |request|
      assert_request(request)
    end
    assert_judge(data: data, judge: judge, run: run, feedback: feedback)
  end

  private def prepare_transport(transport:, run:, feedback:)
    head, runner = automated_feedback_assert_head(transport: transport, run: run)
    2.times do
      assert_runner_with_delivered(run: run, runner: runner, feedback: feedback)
    end
    automated_feedback_assert_body(transport: transport, head: head)
  end

  private def assert_request(request)
    body, repair = assert_body(request)
    prepare_body(body: body, repair: repair)
  end

  private def assert_body(request)
    refute request[:writable]
    inputs = JSON.parse(request[:prompt].lines.last).fetch("inputs")
    body = inputs.dig("feedback", "body")
    repair = inputs["repair_diff"].to_s
    [body, repair]
  end

  private def prepare_body(body:, repair:)
    fixed = body.start_with?("Please add") ? repair.include?("greeting-check.rb") : repair.include?(".downcase")
    {"questions" => [], "decision" => fixed ? "fixed" : "finding", "reason" => body}
  end

  private def assert_runner_with_delivered(run:, runner:, feedback:)
    resumed = Giraffe::Run.load(run.path)
    execute(resumed, data: runner, feedback: feedback)
    assert_equal "delivered", resumed.state["status"]
  end

  private def automated_feedback_assert_head(transport:, run:)
    head, settled = assert_feedback_id(transport: transport, run: run)
    runner = assert_runner_for_reply_fixed_automated_feedback(head: head, settled: settled)
    [head, runner]
  end

  private def read_transport
    @github = PostGitHub.new
    transport = FeedbackTransport.new(github)
    feedback = PrGraph::GitHubFeedback.new(runner: transport)
    run = start(workflow: {"finish" => "DONE"})
    [transport, feedback, run]
  end

  private def prepare_reply_fixed_automated
    data = red_then_green_script
    data["build"][1]["writes"] = {"app.rb" => "puts 'FIXED'.downcase\n# fixed uppercase greeting\n",
                                  "greeting-check.rb" => "require 'open3'\nabort unless Open3.capture2(RbConfig.ruby, 'app.rb').first == \"fixed\\n\"\n"}
    data
  end

  private def assert_judge(data:, judge:, run:, feedback:)
    data["bot_feedback"] = [judge, judge, judge, judge]
    crash_as_attempt_finishes(run, node: "BOT-FEEDBACK")
    assert_raises(Crash) { execute(run, data: data, feedback: feedback) }
  end

  private def assert_feedback_id(transport:, run:)
    assert_equal 2, transport.replies.length, "one reply was sent for each verified fix before the interruption"
    assert_equal %w[issue_comment:comment-1 review:review-1], inputs_of_calls_to("build").last.dig("post_publication_feedback", "evidence").map { |item| item["feedback_id"] }
    head = run.coordinator.snapshot.dig("published", "candidate_sha")
    settled = kept_artifact(run, family: "bot_feedback")["ledger"]
    [head, settled]
  end

  private def assert_runner_for_reply_fixed_automated_feedback(head:, settled:)
    assert_equal [["fixed", head], ["fixed", head]], settled.map { |item| item.values_at("decision", "candidate_sha") }
    runner = self.runner
  end

  private def automated_feedback_assert_body(transport:, head:)
    assert_equal 2, transport.replies.length, "a replay and a rerun do not answer the reviewer again"
    assert transport.replies.all? { |reply| reply.fetch("body").include?("Addressed in #{head}.") }
  end
end

class HarnessReviewAppRepairTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_orca_can_answer_verify_after_a_post_publication_repair_changes_the_head
    feedback, run, runner = read_feedback_for_orca_can_answer_verify
    control, observed = assert_control(run: run, runner: runner, feedback: feedback)
    assert_run_state(observed: observed, control: control, run: run)
    assert_runner_for_orca_can_answer_verify(run: run, runner: runner, feedback: feedback)
  end

  private def read_feedback_for_orca_can_answer_verify
    require_relative "../lib/giraffe/control"
    @github, feedback = PostGitHub.new, CleanFeedback.new
    github.ci = %w[failed passed]
    run, runner = ui_delivery_runner(red_then_green_script, review_app: nil, feedback: feedback)
    [feedback, run, runner]
  end

  private def assert_control(run:, runner:, feedback:)
    execute(run, data: runner, feedback: feedback)
    control = Giraffe::Control.new(run.config)
    observed = control.call("action" => "observe", "id" => run.id).fetch("run")
    assert_equal "waiting_for_answers", observed["status"]
    [control, observed]
  end

  private def assert_run_state(observed:, control:, run:)
    assert_includes observed["actions"], "answer"
    assert_nil observed["publication"]
    assert_equal "pending", observed["nodes"].find { |node| node["id"] == "PUBLISH" }["run_state"]
    control.call("action" => "answer", "id" => run.id, "question_id" => observed["questions"].first.fetch("id"),
                 "revision" => observed["revision"], "request_id" => SecureRandom.uuid, "answer" => "The layout fits.")
  end

  private def assert_runner_for_orca_can_answer_verify(run:, runner:, feedback:)
    execute(run, data: runner, feedback: feedback)
    assert_equal "delivered", run.state["status"]
  end
end

class HarnessReviewAppReplayTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  Replay = Data.define(:run, :runner, :feedback, :review_app)

  def test_a_deployment_survives_a_crash_before_it_is_recorded_without_a_second_one
    replay = prepare_replay(die_after_creating: true)
    assert_crash_before_recording_deployment(replay)
    assert_resumed_deployment(replay)
    assert_replayed_deployment_uses_recorded_result(replay)
  end

  private def prepare_replay(die_after_creating:)
    @github, feedback, review_app = PostGitHub.new, CleanFeedback.new, KeyedReviewApp.new
    review_app.die_after_creating = die_after_creating
    run, runner = ui_delivery_runner(post_publication_script, review_app: review_app, feedback: feedback)
    Replay.new(run: run, runner: runner, feedback: feedback, review_app: review_app)
  end

  private def run_replay(replay, target: replay.run)
    execute(target, data: replay.runner, feedback: replay.feedback, review_app: replay.review_app)
  end

  private def assert_crash_before_recording_deployment(replay)
    assert_raises(Crash) { run_replay(replay) }
    assert_equal 1, replay.review_app.created.length, "the deployment existed when the process died"
  end

  private def assert_resumed_deployment(replay)
    replay.review_app.die_after_creating = false
    resumed = Giraffe::Run.load(replay.run.path)
    run_replay(replay, target: resumed)
    assert_equal "delivered", resumed.state["status"]
    assert_equal 2, replay.review_app.asked, "only the intent was saved, so the effect was asked for again"
  end

  private def assert_replayed_deployment_uses_recorded_result(replay)
    assert_equal 1, replay.review_app.keys.uniq.length, "with the same idempotency key"
    assert_equal 1, replay.review_app.created.length, "and the service answered with the deployment it already had"
    3.times { run_replay(replay, target: Giraffe::Run.load(replay.run.path)) }
    assert_equal 2, replay.review_app.asked, "a rerun finds the recorded result"
  end

  def test_a_deployment_recorded_before_the_result_is_stored_is_not_asked_for_again
    replay = prepare_replay(die_after_creating: false)
    assert_recorded_deployment_not_asked_again(replay)
    assert_equal 1, replay.review_app.created.length
  end

  private def assert_recorded_deployment_not_asked_again(replay)
    crash_as_artifact_is_put(replay.run, family: "browser_review")
    assert_raises(Crash) { run_replay(replay) }
    run_replay(replay, target: Giraffe::Run.load(replay.run.path))
    assert_equal 1, replay.review_app.asked
  end
end

class HarnessReviewAppFailureTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_review_app_deploy_and_scenario_failures_return_to_build
    sources = {"deploy" => "warn 'deploy denied'; exit 3",
               "checkout" => "puts JSON.generate(scenarios: [{name: 'checkout', status: 'failed', reason: 'button hidden'}])"}
    sources.each do |failure, source|
      review_app_failure_assert_source(source: source, failure: failure)
    end
  end

  private def review_app_failure_assert_source(source:, failure:)
    run = assert_source_for_assert_source(source)
    report, edge = assert_report(run: run, failure: failure)
    assert_edge(edge: edge, report: report)
  end

  private def assert_source_for_assert_source(source)
    @github, feedback = PostGitHub.new, CleanFeedback.new
    command = [RbConfig.ruby, "-rjson", "-e", source]
    run, runner = ui_delivery_runner(post_publication_script, review_app: nil, feedback: feedback, review_app_command: command)
    assert_raises(Giraffe::Error) { execute(run, data: runner, feedback: feedback) }
    run
  end

  private def assert_report(run:, failure:)
    report = kept_artifact(run, family: "browser_review")
    assert_equal "failed", report["status"]
    assert_includes report["reason"], failure
    edge = run.events.find { |event| event["e"] == "edge" && event["from"] == "REVIEW-APP" }
    [report, edge]
  end

  private def assert_edge(edge:, report:)
    assert_equal "BUILD", edge["to"]
    assert_includes edge["reason"], report["reason"]
  end
end

class HarnessPlannedScenariosTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  # Answers a deployment, then whatever each test gives it for the scenarios.
  COMMAND = <<~RUBY
    if ENV.fetch("GIRAFFE_ACTION") == "deploy"
      puts JSON.generate(url: "https://review.example.test")
    else
      abort "no deployment" unless JSON.parse(ENV.fetch("GIRAFFE_DEPLOYMENT"))["url"]
      planned = JSON.parse(ENV.fetch("GIRAFFE_SCENARIOS"))
      %s
    end
  RUBY

  def test_planned_scenarios_run_on_the_deployment_and_their_results_are_kept
    run = deliver('puts JSON.generate(scenarios: planned.map { |row| {id: row["id"], status: row["steps"] == ["Open / signed out"] ? "passed" : "failed"} })')
    assert_equal "delivered", run.state["status"]
    assert_equal [{"id" => "B1", "name" => "Greeting shows", "outcome_ids" => ["outcome:greeting"], "status" => "passed"}],
                 kept_artifact(run, family: "browser_review")["scenarios"]
  end

  def test_a_failed_planned_scenario_returns_to_build
    run = stopped_run('puts JSON.generate(scenarios: [{id: "B1", status: "failed", reason: "the page is blank"}])').first
    assert_equal "failed", kept_artifact(run, family: "browser_review")["status"]
    edge = run.events.find { |event| event["e"] == "edge" && event["from"] == "REVIEW-APP" }
    assert_equal "BUILD", edge["to"]
    assert_includes edge["reason"], "Greeting shows: the page is blank"
  end

  def test_a_planned_scenario_without_a_result_stops_the_run_instead_of_passing_or_returning_to_build
    assert_run_stops("puts JSON.generate(scenarios: [])", reason: /no result for planned scenario\(s\): B1/)
    assert_run_stops("warn 'no browser'; exit 4", reason: /no browser/)
  end

  def test_a_visible_change_with_a_review_app_needs_a_scenario_in_its_plan
    run = start(workflow: {"finish" => "DONE"}, review_app_command: ["true"])
    error = assert_raises(StandardError) { execute(run, data: visible_change_without_scenarios) }
    assert_match(/needs at least one browser scenario/, error.message)
  end

  private

  def assert_run_stops(source, reason:)
    run, error = stopped_run(source)
    assert_match reason, error.message
    refute(run.events.any? { |event| event["e"] == "edge" && event["from"] == "REVIEW-APP" })
    refute_equal "delivered", run.state["status"]
  end

  def visible_change_without_scenarios
    data = post_publication_script
    data["plan"][0]["ui"] = true
    data.merge("plan" => data["plan"] * 2)
  end

  def scenario_run(source)
    @github, feedback = PostGitHub.new, CleanFeedback.new
    command = [RbConfig.ruby, "-rjson", "-e", format(COMMAND, source)]
    run, runner = ui_delivery_runner(post_publication_script, review_app: nil, feedback: feedback, review_app_command: command)
    [run, runner, feedback]
  end

  def deliver(source)
    run, runner, feedback = scenario_run(source)
    execute(run, data: runner, feedback: feedback)
    run
  end

  def stopped_run(source)
    run, runner, feedback = scenario_run(source)
    error = assert_raises(Giraffe::Error) { execute(run, data: runner, feedback: feedback) }
    [run, error]
  end
end

class HarnessSeedApprovalTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_review_app_seed_requires_exact_sha256_approval_and_replays_without_seeding_again
    run, runner, feedback, bytes, log = seed_runner
    question, digest = assert_question_for_review_app_seed_requires(run: run, bytes: bytes, log: log)
    seed_approval_assert_question(run: run, question: question, runner: runner, feedback: feedback)
    resumed = assert_seed_written(run, bytes: bytes, digest: digest, log: log)
    assert_resumed_for_review_app_seed_requires(resumed: resumed, runner: runner, feedback: feedback, log: log)
  end

  private def assert_seed_written(run, bytes:, digest:, log:)
    resumed = assert_resumed_for_review_app_seed_requires_2(log: log, bytes: bytes, digest: digest, run: run)
    @expected_seed_digest = digest
    resumed
  end

  attr_reader :expected_seed_digest
  private :expected_seed_digest

  private def assert_question_for_review_app_seed_requires(run:, bytes:, log:)
    question, digest = seed_approval_assert_text(run: run, bytes: bytes)
    assert_text_for_review_app_seed_requires(question: question, bytes: bytes, digest: digest, log: log)
    [question, digest]
  end

  private def assert_resumed_for_review_app_seed_requires_2(log:, bytes:, digest:, run:)
    record = seed_approval_assert_digest(log: log, bytes: bytes, digest: digest)
    resumed = assert_key(run: run, digest: digest, record: record)
  end

  private def seed_approval_assert_text(run:, bytes:)
    assert_equal 1, run.state.fetch("questions").length
    question = run.state.fetch("questions").fetch(0)
    digest = Digest::SHA256.hexdigest(bytes)
    assert_includes question.fetch("text"), digest
    [question, digest]
  end

  private def assert_text_for_review_app_seed_requires(question:, bytes:, digest:, log:)
    assert_includes question.fetch("text"), bytes
    assert_includes question.fetch("id"), digest
    refute File.exist?(log)
  end

  private def seed_approval_assert_question(run:, question:, runner:, feedback:)
    run.answer(question.fetch("id"), text: "yes")
    crash_as_artifact_is_put(run, family: "browser_review")
    assert_raises(Crash) { execute(run, data: runner, feedback: feedback) }
  end

  private def seed_approval_assert_digest(log:, bytes:, digest:)
    assert_equal 1, File.readlines(log).length
    record = JSON.parse(File.readlines(log).fetch(0))
    assert_equal bytes, record.fetch("bytes")
    assert_equal digest, record.fetch("digest")
    record
  end

  private def assert_key(run:, digest:, record:)
    assert_equal File.join(run.directory, "seed-#{digest}"), record.fetch("path")
    assert_includes record.fetch("key"), digest
    resumed = Giraffe::Run.load(run.path)
  end

  private def assert_resumed_for_review_app_seed_requires(resumed:, runner:, feedback:, log:)
    execute(resumed, data: runner, feedback: feedback)
    assert_equal "delivered", resumed.state["status"]
    assert_equal 1, File.readlines(log).length
    assert_seed_digest_after_replay(resumed)
  end

  private def assert_seed_digest_after_replay(resumed)
    assert_equal expected_seed_digest, kept_artifact(resumed, family: "browser_review").dig("seed_manifest", "script_sha256")
  end

  def test_review_app_seed_refusal_prevents_deployment_and_seeding
    run, bytes, log = assert_bytes
    assert_effect(bytes: bytes, run: run, log: log)
  end

  private def assert_bytes
    run, runner, feedback, bytes, log = seed_runner
    run.answer(run.state.fetch("questions").fetch(0).fetch("id"), text: "no")
    error = assert_raises(Giraffe::Error) { execute(run, data: runner, feedback: feedback) }
    assert_includes error.message, "was not approved"
    [run, bytes, log]
  end

  private def assert_effect(bytes:, run:, log:)
    assert_equal bytes, File.binread(File.join(run.directory, "worktree", "seed.rb"))
    refute File.exist?(log)
    refute run.state.fetch("runtime").fetch("effects", {}).values.any? { |effect| %w[deploy seed].include?(effect["effect"]) }
  end
end

class HarnessCiLogAndIgnoredChecksTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_ci_watch_hands_failing_ci_log_to_build_in_post_publication_feedback
    @github = ci_with_failed_log
    data = ci_repair_script
    run = start(workflow: {"finish" => "DONE"})
    execute(run, data: data, feedback: CleanFeedback.new)
    assert_build_received_ci_log(run)
  end

  def test_ci_watch_ignores_configured_non_blocking_checks
    @github = ci_with_ignored_failure
    run = start(workflow: {"finish" => "DONE"}, ignored_checks: ["flaky-preview"])
    execute(run, data: post_publication_script, feedback: CleanFeedback.new)
    assert_equal "delivered", run.state["status"]
    assert_equal ["check-run:1"], kept_artifact(run, family: "ci_result")["authoritative_run_ids"]
  end

  private

  def ci_with_failed_log
    PostGitHub.new.tap do |gh|
      gh.ci = %w[failed passed]
      gh.define_singleton_method(:failed_check_log) { |repo:, check:| "rspec failed on #{repo}: #{check['logical_id']}: expected 200 got 500" }
    end
  end

  def ci_repair_script
    post_publication_script.tap do |data|
      data["build"] << edit("Fix CI failure", content: "puts 'fixed for ci'\n")
      %w[review audit pr_body].each { |key| data[key] *= 2 }
    end
  end

  def assert_build_received_ci_log(run)
    assert_equal "delivered", run.state["status"]
    evidence = inputs_of_calls_to("build").last.dig("post_publication_feedback", "evidence")
    assert_includes evidence.first.fetch("log_excerpt"), "expected 200 got 500"
  end

  def ci_with_ignored_failure
    inject = method(:add_flaky_check)
    PostGitHub.new.tap do |gh|
      original = gh.method(:reconcile_ci)
      gh.define_singleton_method(:reconcile_ci) { |**args| inject.call(original.call(**args)) }
    end
  end

  def add_flaky_check(result)
    flaky = result["checks"].first.merge("logical_id" => "check:github:flaky-preview", "run_id" => "check-run:9", "state" => "failed")
    result.merge("overall" => "failed", "checks" => result["checks"] + [flaky], "authoritative_run_ids" => %w[check-run:1 check-run:9])
  end
end
