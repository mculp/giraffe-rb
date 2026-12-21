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
  PROJECTION = Giraffe::Observer::BotFeedbackWarnings
  EXPECTED = ["Timed out waiting on #{BOT}", "Account or configuration error from #{BOT}: Quota exceeded",
              "Account or configuration error from other-bot"].freeze

  def test_matching_checkpoint_projects_into_snapshot_and_attempt
    run = checkpointed(errors: [{"reviewer" => BOT, "excerpt" => "Quota exceeded"}, {"reviewer" => "other-bot"}])
    snapshot = read(run.id).fetch("run")
    assert_equal [EXPECTED, [BOT]], snapshot.values_at("bot_feedback_warnings", "timed_out_bot_reviewers")
    assert_equal [EXPECTED, [BOT]], latest_attempt(snapshot).values_at("warnings", "timed_out_bot_reviewers")
  end

  def test_matching_checkpoint_projects_into_completion
    run = checkpointed(errors: [{"reviewer" => BOT, "excerpt" => "Quota exceeded"}, {"reviewer" => "other-bot"}])
    payload = Giraffe::Completion.new(run).record
    assert_equal [EXPECTED, [BOT]], payload.values_at("bot_feedback_warnings", "timed_out_bot_reviewers")
    assert_equal payload, stored(run)
    assert_equal payload, Giraffe::Observer::Completion.read(run)["completion"]
  end

  def test_clean_run_adds_no_keys
    run = start
    bot_attempt(run)
    assert_clean_everywhere(run)
  end

  def test_later_clean_attempt_hides_stale_warnings
    run = checkpointed(errors: [{"reviewer" => BOT, "excerpt" => "x"}])
    bot_attempt(run, iteration: 2)
    assert_clean_everywhere(run)
  end

  def test_newer_candidate_hides_warnings
    run = checkpointed(errors: [], sha: "a" * 40)
    assert_equal({}, projected(candidate: "b" * 40, run: run))
    refute_empty projected(candidate: "a" * 40, run: run)
    refute_empty projected(candidate: nil, run: run)
  end

  def test_error_without_excerpt_has_no_trailing_text
    result = sanitized(errors: [{"reviewer" => BOT, "excerpt" => " "}, {"reviewer" => " "}])
    assert_equal ["Account or configuration error from #{BOT}"], result["bot_feedback_warnings"]
  end

  def test_empty_blank_and_non_string_entries_add_nothing
    junk = {errors: [{"reviewer" => " "}, "junk", nil, {"excerpt" => "x"}], timed_out: [" ", "", nil, 5]}
    assert_equal({}, sanitized(**junk))
    assert_clean_everywhere(checkpointed(**junk))
  end

  def test_duplicates_listed_once_in_first_seen_order
    result = sanitized(errors: [], timed_out: ["b-bot", BOT, " ", "b-bot", BOT])
    assert_equal ["b-bot", BOT], result["timed_out_bot_reviewers"]
    assert_equal ["Timed out waiting on b-bot", "Timed out waiting on #{BOT}"], result["bot_feedback_warnings"]
  end

  # The store refuses secret-looking state, so the projection is exercised on a stand-in run.
  def test_secrets_are_masked
    token = "ghp_#{"a1B2c3D4e5F6g7H8i9J0k1L2m3N4o5P6q7R8"}"
    result = sanitized(errors: [{"reviewer" => BOT, "excerpt" => "bad #{token}"}], timed_out: [token])
    refute_includes result.values.flatten.join, token
    assert_includes result["bot_feedback_warnings"].last, "[REDACTED]"
  end

  def test_observing_writes_nothing_to_the_journal
    run = checkpointed(errors: [{"reviewer" => BOT}])
    before = File.binread(journal(run))
    read(run.id)
    PROJECTION.project(run)
    assert_equal before, File.binread(journal(run))
  end

  private

  def checkpointed(errors:, timed_out: [BOT, BOT], sha: nil)
    run = start
    run.checkpoint("bot_feedback_warnings", value: {"attempt_id" => bot_attempt(run), "candidate_sha" => sha,
                                                    "timed_out_bot_reviewers" => timed_out, "reviewer_errors" => errors})
    run
  end

  def projected(candidate:, run:)
    state = run.coordinator.recorded_view(verify_blobs: false)["state"]
    PROJECTION.project(run, state: state, current_candidate: candidate)
  end

  def sanitized(errors:, timed_out: [])
    warning = {"attempt_id" => "a1", "timed_out_bot_reviewers" => timed_out, "reviewer_errors" => errors}
    run = Struct.new(:state).new({"runtime" => {"bot_feedback_warnings" => warning}})
    attempts = {"a1" => {"node" => "BOT-FEEDBACK", "attempt_id" => "a1", "start_seq" => 1}}
    PROJECTION.project(run, state: {"attempts" => attempts})
  end

  def journal(run) = File.join(run.directory, "run.state.jsonl")

  def stored(run) = JSON.parse(File.read(File.join(run.directory, "completion.json")))

  def latest_attempt(snapshot)
    nodes = snapshot.fetch("nodes")
    nodes = nodes.values if nodes.is_a?(Hash)
    nodes.find { |node| node["id"] == "BOT-FEEDBACK" }.fetch("attempts").last
  end

  def assert_clean_everywhere(run)
    snapshot = read(run.id).fetch("run")
    [snapshot, Giraffe::Completion.new(run).record, latest_attempt(snapshot)].each do |view|
      %w[bot_feedback_warnings timed_out_bot_reviewers warnings].each { |key| refute view.key?(key), key }
    end
  end

  def bot_attempt(run, iteration: 1)
    SecureRandom.uuid.tap do |id|
      %w[start done].each { |phase| emit(fields: {"phase" => phase, "iteration" => iteration}, id: id, run: run) }
    end
  end

  def emit(fields:, id:, run:)
    payload = {"e" => "node", "node" => "BOT-FEEDBACK", "attempt_id" => id}.merge(fields)
    PrGraph::EventLog.new.emit(run.path, run_id: run.id, session: run.state["session"], payload: payload)
  end
end
