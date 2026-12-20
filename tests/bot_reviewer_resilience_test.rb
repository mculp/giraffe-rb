# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe"

class BotReviewerResilienceTest < Minitest::Test
  SHA = "b" * 40
  BOT = "devin-ai-integration[bot]"
  LINK = "Could not match GitHub user. Please make sure your GitHub account is linked."
  Ctx = Struct.new(:run, :node, :attempt, :checkpoints) do
    def checkpoint(key, value:) = checkpoints << [key, value]
  end
  Coord = Struct.new(:notes) do
    def partial(_node, attempt_id:, note:) = notes << [attempt_id, note]
  end
  Run = Struct.new(:config, :coordinator) do
    def check_cancelled! = nil
  end

  def test_action_validation
    [nil, "pause", "continue"].each { |v| Giraffe::PostPublicationConfig.validate!("bot_review_timeout_action" => v) }
    ["skip", "", 3].each do |v|
      assert_raises(Giraffe::Error) { Giraffe::PostPublicationConfig.validate!("bot_review_timeout_action" => v) }
    end
  end

  def test_pause_and_default_timeout_keep_message
    [{}, {"bot_review_timeout_action" => "pause"}].each do |extra|
      error = assert_raises(Giraffe::Error) { run_wait(extra) { {"feedback" => []} } }
      assert_equal "Bot reviewers (#{BOT}) still pending after 2 checks; resume the run to keep waiting", error.message
    end
  end

  def test_continue_timeout_returns_manifest_and_warns
    manifest = {"feedback" => [item("review", sha: "c" * 40)]}
    result, ctx, = run_wait("bot_review_timeout_action" => "continue") { manifest }
    assert_same manifest, result
    assert_equal [BOT], ctx.checkpoints.dig(0, 1, "timed_out_bot_reviewers")
    assert_includes ctx.run.coordinator.notes.last[1], BOT
  end

  def test_real_reviews_and_summary_comments_satisfy_wait
    [item("review", sha: SHA, body: "No Issues Found"), item("review", sha: SHA, body: ""),
     item("review_comment", sha: SHA), item("issue_comment", body: "Looks good")].each do |it|
      _, ctx, slept = run_wait({}) { {"feedback" => [it]} }
      assert_empty ctx.checkpoints + slept
    end
  end

  def test_account_error_pauses_by_default
    error = assert_raises(Giraffe::Error) { run_wait({}) { {"feedback" => [item("issue_comment", body: LINK)]} } }
    assert_includes error.message, BOT
    assert_includes error.message, "account or configuration error"
  end

  def test_account_error_continues_without_sleeping
    manifest = {"feedback" => [item("issue_comment", body: LINK)]}
    result, ctx, slept = run_wait("bot_review_timeout_action" => "continue") { manifest }
    entry = ctx.checkpoints.dig(0, 1, "reviewer_errors", 0)
    assert_equal [manifest, [], BOT, "fb-1"], [result, slept, entry["reviewer"], entry["feedback_id"]]
    assert_includes [entry["excerpt"], ctx.run.coordinator.notes.last[1]].join, BOT
  end

  def test_other_error_notices_are_not_reviews
    ["Authentication failed", "Subscription required", "Quota exceeded"].each do |body|
      assert_raises(Giraffe::Error) { run_wait({}) { {"feedback" => [item("issue_comment", body: body)]} } }
    end
  end

  private

  def run_wait(extra, &observe)
    config = {"bot_reviewers" => [BOT], "bot_review_timeout" => 30, "poll_seconds" => 15}.merge(extra)
    ctx, slept = Ctx.new(Run.new(config, Coord.new([])), "BOT-FEEDBACK", "att-1", []), []
    waiter = Giraffe::Steps::BotFeedback::ReviewerWait.new(ctx, candidate: SHA, since_at: "2026-12-20T00:00:00Z", sleeper: ->(s) { slept << s })
    [waiter.wait(&observe), ctx, slept]
  end

  def item(kind, sha: nil, body: "x")
    {"kind" => kind, "remote_state" => "active", "relevant_sha" => sha, "updated_at" => "2026-12-20T00:05:00Z",
     "feedback_id" => "fb-1", "body" => body, "author" => {"login" => BOT}}
  end
end
