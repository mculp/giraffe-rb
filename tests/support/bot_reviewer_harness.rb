# frozen_string_literal: true

require "minitest/autorun"
require_relative "../../lib/giraffe/config"
require_relative "../../lib/giraffe/steps/bot_feedback"
require_relative "../../lib/pr_graph/contracts/feedback_contract"

# Shared fakes and builders for bot reviewer wait tests.
module BotReviewerHarness
  SHA = "b" * 40
  BOT = "devin-ai-integration[bot]"
  LINK_ERROR = "Could not match GitHub user octocat. Please make sure your GitHub account is linked to your account."
  FakeContext = Struct.new(:run, :node, :attempt, :checkpoints) do
    def checkpoint(key, value:) = checkpoints << [key, value]
  end
  FakeCoordinator = Struct.new(:notes) do
    def partial(_node, attempt_id:, note:) = notes << [attempt_id, note]
  end
  FakeRun = Data.define(:config, :coordinator) do
    def check_cancelled! = nil
  end

  private

  def assert_satisfied(items)
    context = build_context(reviewer_config.merge("bot_review_timeout_action" => "continue"))
    result = waiter(context).wait { manifest(items) }
    assert_equal [items, [], []], [result["feedback"], context.checkpoints, context.run.coordinator.notes]
  end

  def config_with(action)
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge("repo" => Dir.pwd, "checks" => [["true"]], "spec_command" => ["true", "{spec}"], "bot_review_timeout_action" => action))
  end

  def continue_context = build_context(reviewer_config.merge("bot_review_timeout_action" => "continue"))

  def reviewer_config = {"bot_reviewers" => [BOT], "bot_review_timeout" => 30, "poll_seconds" => 15}

  def manifest(feedback = [])
    PrGraph::FeedbackContract::MANIFEST_KEYS.to_h { |key| [key, nil] }.merge("feedback" => feedback)
  end

  def build_context(config)
    FakeContext.new(FakeRun.new(config: config, coordinator: FakeCoordinator.new([])), "BOT-FEEDBACK", "att-1", [])
  end

  def waiter(context, sleeper: ->(_) {})
    Giraffe::Steps::BotFeedback::ReviewerWait.new(context, candidate: SHA, since_at: "2026-12-20T00:00:00Z", sleeper: sleeper)
  end

  def item(kind:, sha:, body: "", at: "2026-12-20T00:02:00Z")
    {"feedback_id" => "fb-#{kind}", "kind" => kind, "remote_state" => "active", "relevant_sha" => sha, "updated_at" => at, "body" => body, "author" => {"login" => BOT}}
  end

  def error_item(body) = item(kind: "issue_comment", sha: nil, body: body, at: "2026-12-20T00:05:00Z")
end
