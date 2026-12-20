# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/bot_reviewer_harness"

class BotReviewerTimeoutTest < Minitest::Test
  include BotReviewerHarness

  def test_config_accepts_and_rejects_timeout_action
    %w[pause continue].each { |a| assert_equal a, config_with(a).data["bot_review_timeout_action"] }
    assert_nil config_with(nil).data["bot_review_timeout_action"]
    ["skip", "", 5].each { |a| assert_raises(Giraffe::Error) { config_with(a) } }
  end

  def test_empty_reviewers_observes_once_without_warning
    context, calls = build_context({}), 0
    waiter(context).wait { calls += 1; manifest }
    assert_equal [1, [], []], [calls, context.checkpoints, context.run.coordinator.notes]
  end

  def test_pause_timeout_keeps_existing_message
    [{}, {"bot_review_timeout_action" => "pause"}].each do |extra|
      error = assert_raises(Giraffe::Error) { waiter(build_context(reviewer_config.merge(extra))).wait { manifest } }
      assert_equal "Bot reviewers (#{BOT}) still pending after 2 checks; resume the run to keep waiting", error.message
    end
  end

  def test_continue_timeout_returns_manifest_unchanged
    context = build_context(reviewer_config.merge("bot_review_timeout_action" => "continue"))
    result = waiter(context).wait { manifest }
    assert_equal PrGraph::FeedbackContract::MANIFEST_KEYS.sort, result.keys.sort
  end

  def test_continue_timeout_records_warning_checkpoint_and_note
    context = build_context(reviewer_config.merge("bot_review_timeout_action" => "continue"))
    waiter(context).wait { manifest }
    assert_equal ["bot_feedback_warnings"], context.checkpoints.map(&:first)
    assert_equal [SHA, [BOT], []], context.checkpoints.first.last.values_at("candidate_sha", "timed_out_bot_reviewers", "reviewer_errors")
    assert_equal 1, context.run.coordinator.notes.count { |_, note| note.include?("timed out waiting on #{BOT}") }
  end

  def test_continue_timeout_returns_latest_observed_feedback
    context = build_context(reviewer_config.merge("bot_review_timeout_action" => "continue"))
    other = item(kind: "review", sha: "c" * 40)
    result = waiter(context).wait { manifest([other]) }
    assert_equal [other], result["feedback"]
  end

  def test_review_bodies_and_inline_comments_satisfy_wait
    [item(kind: "review", sha: SHA, body: "No Issues Found"), item(kind: "review", sha: SHA, body: ""),
     item(kind: "review_comment", sha: SHA, body: "nit")].each { |entry| assert_satisfied([entry]) }
  end

  def test_summary_issue_comment_satisfies_wait
    assert_satisfied([item(kind: "issue_comment", sha: nil, body: "Reviewed the changes; looks fine.", at: "2026-12-20T00:05:00Z")])
  end

  def test_clean_reviewer_run_records_nothing
    context = build_context(reviewer_config)
    waiter(context).wait { manifest([item(kind: "review", sha: SHA)]) }
    assert_equal [[], []], [context.checkpoints, context.run.coordinator.notes]
  end

end

class BotReviewerAccountErrorTest < Minitest::Test
  include BotReviewerHarness

  def test_account_notices_do_not_satisfy_wait
    ["authentication failed", "Subscription required", "Quota exceeded for plan", "Unable to authenticate"].push(LINK_ERROR).each do |body|
      notice = error_item(body)
      assert_raises(Giraffe::Error) { waiter(build_context(reviewer_config)).wait { manifest([notice]) } }
    end
  end

  def test_account_error_pause_names_reviewer
    error = assert_raises(Giraffe::Error) { waiter(build_context(reviewer_config)).wait { manifest([error_item(LINK_ERROR)]) } }
    assert_includes error.message, BOT
    assert_includes error.message, "account or configuration error"
  end

  def test_account_error_continue_returns_at_once
    slept = []
    context = build_context(reviewer_config.merge("bot_review_timeout_action" => "continue"))
    result = waiter(context, sleeper: ->(sec) { slept << sec }).wait { manifest([error_item(LINK_ERROR)]) }
    assert_equal [[], 1], [slept, result["feedback"].size]
  end

  def test_account_error_continue_records_error_in_checkpoint
    context = continue_context
    waiter(context).wait { manifest([error_item(LINK_ERROR)]) }
    entry = context.checkpoints.first.last["reviewer_errors"].first
    assert_equal [BOT, "fb-issue_comment"], entry.values_at("reviewer", "feedback_id")
    assert_includes entry["excerpt"], "Could not match GitHub user"
  end

  def test_account_error_continue_notes_the_reviewer
    context = continue_context
    waiter(context).wait { manifest([error_item(LINK_ERROR)]) }
    assert_includes context.run.coordinator.notes.first.last, "error from #{BOT}"
  end
end
