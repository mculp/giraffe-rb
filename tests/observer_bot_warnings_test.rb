# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "securerandom"
require_relative "../lib/giraffe"
require_relative "../lib/giraffe/observer"
require_relative "../lib/giraffe/completion"
require_relative "support/observer_run_fixture"

class ObserverBotWarningsTest < Minitest::Test
  include ObserverRunFixture

  BOT = "example-review-bot"

  def test_completion_projects_warnings_for_the_latest_attempt
    run = start.tap { |started| checkpoint(started, bot_attempt(started, 1), "excerpt" => "Quota exceeded") }
    payload = Giraffe::Completion.new(run).record
    assert_equal [BOT], payload["timed_out_bot_reviewers"]
    assert_includes payload["bot_feedback_warnings"], "Account or configuration error from #{BOT}: Quota exceeded"
    assert_equal payload, stored(run)
  end

  def test_clean_run_adds_no_keys
    run = start
    bot_attempt(run, 1)
    assert_clean Giraffe::Completion.new(run).record
  end

  def test_later_clean_attempt_hides_stale_warnings
    run = start
    checkpoint(run, bot_attempt(run, 1), "excerpt" => "x")
    bot_attempt(run, 2)
    assert_clean Giraffe::Completion.new(run).record
  end

  def test_blank_error_without_excerpt_and_redaction
    run = start
    checkpoint(run, bot_attempt(run, 1), "excerpt" => "")
    assert_includes Giraffe::Completion.new(run).record["bot_feedback_warnings"], "Account or configuration error from #{BOT}"
  end

  def test_empty_lists_add_nothing
    run = start
    attempt = bot_attempt(run, 1)
    run.checkpoint("bot_feedback_warnings", value: {"attempt_id" => attempt, "candidate_sha" => nil,
                                                    "timed_out_bot_reviewers" => [" ", ""], "reviewer_errors" => []})
    refute Giraffe::Completion.new(run).record.key?("bot_feedback_warnings")
  end

  private

  def stored(run) = JSON.parse(File.read(File.join(run.directory, "completion.json")))

  def assert_clean(payload)
    refute payload.key?("bot_feedback_warnings")
    refute payload.key?("timed_out_bot_reviewers")
  end

  def bot_attempt(run, iteration)
    id = SecureRandom.uuid
    %w[start done].each { |phase| emit(run, phase, id, iteration) }
    id
  end

  def emit(run, phase, id, iteration)
    payload = {"e" => "node", "node" => "BOT-FEEDBACK", "attempt_id" => id, "iteration" => iteration, "phase" => phase}
    PrGraph::EventLog.new.emit(run.path, run_id: run.id, session: run.state["session"], payload: payload)
  end

  def checkpoint(run, attempt, error)
    run.checkpoint("bot_feedback_warnings", value: {
                     "attempt_id" => attempt, "candidate_sha" => nil, "timed_out_bot_reviewers" => [BOT, BOT],
                     "reviewer_errors" => [{"reviewer" => BOT, "feedback_id" => "f1"}.merge(error)]
                   })
  end
end
