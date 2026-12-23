# frozen_string_literal: true

require_relative "support/harness_fixture"
require_relative "support/feedback_recheck_fixture"

# A run stopped with bot findings queued for BUILD, resumed after a person has dealt with the threads, or has not.
class BotFeedbackResumeRecheckTest < Minitest::Test
  include HarnessFixture
  include FeedbackRecheckFixture

  def test_threads_resolved_before_a_resume_deliver_without_another_build
    resumed = resume(stopped_run.tap { resolve_all })
    assert_equal ["delivered", 1, 2, 1], [resumed.state["status"], *attempts(resumed, nodes: %w[BUILD BOT-FEEDBACK DESC-SYNC])]
    assert_equal ["finding"], judged, "threads resolved on GitHub need no model call"
    assert_cleared(resumed)
    assert_journaled(resumed)
  end

  def test_outdated_threads_count_as_dealt_with
    run = stopped_run
    transport.threads.each { |thread| thread.outdated = true }
    assert_equal ["delivered", 1], [(resumed = resume(run)).state["status"], *attempts(resumed)]
  end

  def test_one_thread_still_open_goes_to_build_with_the_queued_evidence
    run = stopped_run("FIRST", "SECOND").tap { transport.threads.first.resolved = true }
    resumed = resume(run)
    assert_equal ["delivered", 2, "open", ["review_comment:SECOND-1"]],
                 [resumed.state["status"], *attempts(resumed), *recheck(resumed).values_at("outcome", "open_findings")]
    assert_equal %w[FIRST SECOND], build_evidence
  end

  def test_an_edited_comment_on_an_open_thread_is_still_the_finding
    run = stopped_run
    transport.threads.first.entries.first.updated_at = "2026-12-20T00:09:00Z"
    resumed = resume(run)
    assert_equal ["open", 2], [recheck(resumed)["outcome"], *attempts(resumed)]
  end

  def test_a_failed_lookup_goes_to_build_as_before
    run = stopped_run.tap { resolve_all }
    flaky.failures = 1
    resumed = resume(run)
    assert_equal ["lookup_failed", "GitHub is unreachable", 2], [*recheck(resumed).values_at("outcome", "error"), *attempts(resumed)]
  end

  def test_a_new_finding_posted_since_is_judged_and_can_be_settled_on_the_next_resume
    run = stopped_run.tap { resolve_all }
    transport.add_thread("LATE", body: "🔴 **Something else**")
    assert_stopped_at_build(run)
    resolve_all
    assert_equal ["delivered", 1, 3], [(resumed = resume(run, cap: nil)).state["status"], *attempts(resumed, nodes: %w[BUILD BOT-FEEDBACK])]
  end

  def test_the_finding_goes_to_build_within_one_process_without_a_second_read
    setup_reviewer("ONLY")
    run = start(workflow: {"finish" => "DONE"})
    execute(run, data: scripted, feedback: feedback)
    assert_equal ["delivered", 2], [run.state["status"], *attempts(run)]
    assert_nil recheck(run)
  end

  private

  def assert_stopped_at_build(run)
    assert_raises(Giraffe::RunLimitExceeded) { resume(run, cap: nil) }
    assert_equal [1, 2], attempts(run, nodes: %w[BUILD BOT-FEEDBACK])
  end

  def assert_cleared(run)
    assert_equal ["settled", nil, []], recheck(run).values_at("outcome", "error", "open_findings")
    assert_empty queue(run)
    assert_equal [nil, []], run.state["runtime"].values_at("post_publication_feedback", "bot_feedback_repairs")
  end

  def assert_journaled(run)
    last = run.coordinator.snapshot["attempts"].values.select { |row| row["node"] == "BOT-FEEDBACK" }.max_by { |row| row["start_seq"] }
    notes = run.events.select { |event| event["phase"] == "partial" && event["attempt_id"] == last["attempt_id"] }.map { |event| event["note"] }
    assert_equal 2, notes.length
    assert_match(/no queued bot finding is still open.*instead of BUILD/, notes.first)
    assert_match(/queued BUILD repair cleared/, notes.last)
  end
end
