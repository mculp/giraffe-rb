# frozen_string_literal: true

require "minitest/autorun"
require "securerandom"
require_relative "support/harness_fixture"
require_relative "support/workflow_live_gate_helpers"
require_relative "../lib/giraffe/control"

# A run that parks on a person must stay at the revision its park write made, so a client that observed
# that revision can answer it. A genuinely changed run must still refuse the stale reply.
module ParkedRunReading
  private def parked_rows(run) = Giraffe::Run.load(run.path).store.read_states.select { |row| row["status"] }

  private def assert_parked_last(run)
    rows = parked_rows(run)
    assert_equal "waiting_for_answers", rows.last["status"]
    refute_equal "waiting_for_answers", rows[-2]["status"], "a write followed the park write"
    rows.last
  end

  private def observed(run, config:)
    Giraffe::Control.new(config).call("action" => "observe", "id" => run.id).fetch("run")
  end
end

class ParkRevisionQuestionTest < Minitest::Test
  include HarnessFixture
  include ParkedRunReading

  def test_question_park_is_one_write_that_carries_elapsed_time_and_can_be_answered_at_once
    run = parked_on_question
    row = assert_parked_last(run)
    assert_operator row.dig("runtime", "elapsed_seconds"), :>=, 0
    first, second = [observed(run, config: config), observed(run, config: config)]
    assert_equal [row["revision"]] * 2, [first["revision"], second["revision"]]
    assert_equal "accepted", answer(run, revision: first["revision"])["status"]
    assert_includes Giraffe::Run.load(run.path).state["answers"].to_json, "Hello"
  end

  def test_a_real_change_after_observing_refuses_the_reply_and_applies_nothing
    run = parked_on_question
    seen = observed(run, config: config)["revision"]
    Giraffe::Run.load(run.path).update(error: "changed by someone else")
    error = assert_raises(Giraffe::Error) { answer(run, revision: seen) }
    assert_match(/stale revision: expected #{seen}, current #{seen + 1}/, error.message)
    assert_empty Giraffe::Run.load(run.path).state["answers"].to_h
  end

  def test_observer_hides_answer_and_approve_while_the_harness_lock_is_held
    run = parked_on_question
    assert_includes observed(run, config: config)["actions"], "answer"
    File.open(File.join(run.directory, "harness.lock"), File::RDWR | File::CREAT) do |lock|
      lock.flock(File::LOCK_EX)
      held = observed(run, config: config)["actions"]
      assert_includes held, "cancel"
      assert_empty held & %w[answer approve]
    end
  end

  private def parked_on_question
    run = start
    execute(run, data: script.merge("triage" => [{"questions" => ["Which greeting?"]}]))
    run
  end

  private def answer(run, revision:)
    question = Giraffe::Run.load(run.path).state["questions"].first
    Giraffe::Control.new(config).call("action" => "answer", "id" => run.id, "request_id" => SecureRandom.uuid, "question_id" => question["id"], "answer" => "Hello", "revision" => revision)
  end
end

class ParkRevisionGateTest < Minitest::Test
  include WorkflowLiveGateSupport::Fixtures
  include ParkedRunReading

  def test_approval_park_is_one_write_that_keeps_elapsed_time
    run = gated_waiting_run
    refute_nil approval_question(run)
    row = assert_parked_last(run)
    assert_operator row.dig("runtime", "elapsed_seconds"), :>, 0
    assert_equal row["revision"], Giraffe::Run.load(run.path).state["revision"]
  end
end

class ParkRevisionBuildTest < Minitest::Test
  include HarnessFixture
  include ParkedRunReading

  def test_build_question_park_records_its_interruption_in_the_park_write
    run, runner = recovery_read_runner(edit: true, how: :questions, mode: nil)
    execute(run, data: runner)
    row = assert_parked_last(run)
    entry = row.dig("runtime", "interruptions").values.first
    assert_equal ["open", "questions", ["app.rb"], ["notes.txt"]], entry.values_at("status", "reason", "modified", "untracked")
    assert_operator row.dig("runtime", "elapsed_seconds"), :>, 0
  end
end
