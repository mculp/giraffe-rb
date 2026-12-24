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
  Feedback = Data.define(:replies, :resolved) do
    def reply_to_feedback(**reply) = replies << reply
    def resolve_thread(item:, **) = resolved << item["thread_id"]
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
    @effects, @feedback = {}, Feedback.new(replies: [], resolved: [])
  end

  def test_an_edited_comment_is_not_answered_again_for_the_same_commit
    %w[before after].each { |revision| assert_equal :finished, step(revision, fixed_by: SHA) }
    assert_equal ["Addressed in #{SHA}."], feedback.replies.map { |reply| reply[:body] }
  end

  def test_a_fix_made_by_an_earlier_commit_is_not_answered_again
    step("before", fixed_by: "a" * 40)
    assert_empty feedback.replies
  end

  def test_a_declined_finding_is_given_its_reason_once_and_nothing_is_resolved
    %w[before after].each { |revision| answer(row(revision), entry: {"decision" => "declined", "reason" => "The ticket asks for it."}) }
    assert_equal ["About \"Round the fee up\": No change made. The ticket asks for it."], feedback.replies.map { |reply| reply[:body] }
    assert_empty feedback.resolved
  end

  private

  attr_reader :effects, :feedback

  def step(revision, fixed_by:) = answer(row(revision), entry: {"decision" => "fixed", "candidate_sha" => fixed_by})

  def row(revision)
    {"feedback_id" => "issue_comment:1", "revision" => revision, "remote_state" => "active", "body" => "**Round the fee up**\n\nIt loses cents.",
     "author" => {"classification" => "automated"}}
  end

  def answer(item, entry:)
    manifest = {"wake_id" => "w", "overall" => "clean", "feedback" => [item], "ledger" => [item.slice("feedback_id", "revision").merge(entry)]}
    Giraffe::Steps::BotFeedback.new.call(Context.new(manifest, effects, feedback))
  end
end

# What is said in a review thread, and which threads are resolved.
class BotFeedbackThreadAnswerTest < Minitest::Test
  SHA = "b" * 40
  BOT, PERSON = [{"classification" => "automated"}, {"classification" => "human"}].freeze
  MARKER = PrGraph::GitHub::FeedbackReply::MARKER

  def test_a_fixed_thread_is_resolved_and_a_declined_one_is_left_open
    assert_equal [true, false], [fixed, {"decision" => "declined", "reason" => "No."}].map { |entry| resolves?([comment(1)], entry: entry) }
  end

  def test_a_thread_that_a_person_has_joined_is_left_for_them
    assert resolves?([comment(1), comment(2, author: PERSON, body: "Addressed in an earlier commit.\n\n#{MARKER}1 -->")], entry: fixed)
    refute resolves?([comment(1), comment(2, author: PERSON, body: "I disagree with this one.")], entry: fixed)
  end

  def test_an_answer_to_a_reply_does_not_resolve_the_thread
    answers = answers([comment(1), comment(2)], entry: fixed.merge("feedback_id" => "review_comment:2"))
    assert_equal [false], answers.all.map { |answer| answers.resolves?(answer) }
  end

  def test_the_reason_notifies_nobody_and_carries_no_secret
    reason = "@octocat asked for `@name`, and ghp_#{'a1B2c3D4e5F6g7H8i9J0k1L2m3N4o5P6q7R8'} is only a sample. Ask dev@example.com."
    text = answers([comment(1)], entry: {"decision" => "declined", "reason" => reason}).all.first.text
    assert_equal "No change made. @\u200Boctocat asked for `@\u200Bname`, and [REDACTED] is only a sample. Ask dev@example.com.", text
  end

  private

  def fixed = {"decision" => "fixed", "candidate_sha" => SHA}

  def comment(number, author: BOT, body: "The total is wrong")
    {"feedback_id" => "review_comment:#{number}", "remote_id" => number.to_s, "revision" => "r", "thread_id" => "T1", "remote_state" => "active", "body" => body, "author" => author}
  end

  def answers(comments, entry:)
    ledger = [comments.first.slice("feedback_id", "revision").merge(entry)]
    threads = [{"thread_id" => "T1", "comment_ids" => comments.map { |row| row["remote_id"] }}]
    Giraffe::Steps::BotFeedback::Answers.new({"feedback" => comments, "ledger" => ledger, "threads" => threads}, candidate: SHA)
  end

  def resolves?(comments, entry:) = answers(comments, entry: entry).then { |answers| answers.resolves?(answers.all.first) }
end
