# frozen_string_literal: true

require_relative "support/bot_reviewer_harness"

# A fixed finding is answered once for each commit that fixed it, whatever revision the bot's edits give it.
class BotFeedbackReplyTest < Minitest::Test
  SHA = "b" * 40
  PUBLISHED = {"repository" => {"id" => "R_1", "name_with_owner" => "acme/app"},
               "pull_request" => {"id" => "PR_1", "number" => 12, "state" => "open", "head_sha" => SHA, "head_ref" => "fix", "base_ref" => "main"}}.freeze
  Github = Data.define(:live) do
    def reconcile_pr(**) = live
  end
  Feedback = Data.define(:replies) do
    def reply_to_feedback(**reply) = replies << reply
  end
  Context = Struct.new(:manifest, :effects, :feedback) do
    def artifact_record(_family) = {"candidate_sha" => SHA}
    def artifact(_family) = PUBLISHED
    def attempted_artifact(_family) = manifest
    def github = Github.new(live: PUBLISHED)
    def run = Struct.new(:state).new({"runtime" => {}})
    def effect(key) = effects[key]
    def record_effect(key, record:) = effects[key] = record
    def fire_wake(*, **) = nil
    def finish = :finished
    def node = "BOT-FEEDBACK"
  end

  def setup
    @effects, @feedback = {}, Feedback.new(replies: [])
  end

  def test_an_edited_comment_is_not_answered_again_for_the_same_commit
    %w[before after].each { |revision| assert_equal :finished, step(revision, fixed_by: SHA) }
    assert_equal ["Addressed in #{SHA}."], feedback.replies.map { |reply| reply[:body] }
  end

  def test_a_fix_made_by_an_earlier_commit_is_not_answered_again
    step("before", fixed_by: "a" * 40)
    assert_empty feedback.replies
  end

  private

  attr_reader :effects, :feedback

  def step(revision, fixed_by:)
    Giraffe::Steps::BotFeedback.new.call(Context.new(manifest(revision, fixed_by: fixed_by), effects, feedback))
  end

  def manifest(revision, fixed_by:)
    item = {"feedback_id" => "issue_comment:1", "revision" => revision, "remote_state" => "active", "author" => {"classification" => "automated"}}
    entry = item.slice("feedback_id", "revision").merge("decision" => "fixed", "candidate_sha" => fixed_by)
    {"wake_id" => "w", "overall" => "clean", "feedback" => [item], "ledger" => [entry]}
  end
end
