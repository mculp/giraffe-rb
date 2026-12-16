# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "stringio"
require "tmpdir"
require_relative "../lib/giraffe/cli"
require_relative "../lib/giraffe/run_state"
require_relative "support/control_answer_cli_fixture"

class RunStateAnswerTest < Minitest::Test
  def test_run_state_keeps_waiting_for_answers_until_final_question_is_answered
    q2, q3, state = pending_state

    state = answer_first_question(state: state, q2: q2, q3: q3)
    state = answer_second_question(state: state, q3: q3)
    assert_final_state(state)
  end

  private def pending_state
    q1 = {"id" => "q1", "text" => "First?"}
    q2 = {"id" => "q2", "text" => "Second?"}
    q3 = {"id" => "q3", "text" => "Third?"}
    state = {"status" => "waiting_for_answers", "questions" => [q1, q2, q3], "answers" => {}, "error" => nil}
    [q2, q3, state]
  end

  private def answer_first_question(state:, q2:, q3:)
    first = Giraffe::RunState.answer(state, id: "q1", text: "One")
    assert_equal "waiting_for_answers", first[:status]
    assert_equal [q2, q3], first[:questions]

    state = state.merge(first.transform_keys(&:to_s))
  end

  private def answer_second_question(state:, q3:)
    second = Giraffe::RunState.answer(state, id: "q2", text: "Two")
    assert_equal "waiting_for_answers", second[:status]
    assert_equal [q3], second[:questions]

    state = state.merge(second.transform_keys(&:to_s))
  end

  private def assert_final_state(state)
    third = Giraffe::RunState.answer(state, id: "q3", text: "Three")
    assert_equal "paused", third[:status]
    assert_empty third[:questions]
    assert_equal %w[q1 q2 q3], third[:answers].keys
  end

  def test_run_state_answer_batch_is_atomic_and_tracks_remaining_status
    q3, state = batch_state

    assert_partial_batch(state: state, q3: q3)

    assert_complete_batch(state)

    assert_invalid_batch(state)
  end

  private def batch_state
    q1 = {"id" => "q1", "text" => "First?"}
    q2 = {"id" => "q2", "text" => "Second?"}
    q3 = {"id" => "q3", "text" => "Third?"}
    state = {"status" => "waiting_for_answers", "questions" => [q1, q2, q3], "answers" => {}, "error" => nil}
    [q3, state]
  end

  private def assert_partial_batch(state:, q3:)
    partial = Giraffe::RunState.answer_batch(state, pairs: [["q1", "One"], ["q2", "Two"]])
    assert_equal "waiting_for_answers", partial[:status]
    assert_equal [q3], partial[:questions]
    assert_equal %w[q1 q2], partial[:answers].keys
  end

  private def assert_complete_batch(state)
    complete = Giraffe::RunState.answer_batch(state, pairs: [["q1", "One"], ["q2", "Two"], ["q3", "Three"]])
    assert_equal "paused", complete[:status]
    assert_empty complete[:questions]
  end

  private def assert_invalid_batch(state)
    assert_match(/duplicate question q1/, assert_raises(Giraffe::Error) { Giraffe::RunState.answer_batch(state, pairs: [["q1", "One"], ["q1", "Again"]]) }.message)
    assert_match(/no open question missing/, assert_raises(Giraffe::Error) { Giraffe::RunState.answer_batch(state, pairs: [["q1", "One"], ["missing", "Two"]]) }.message)
    assert_match(/cannot be empty/, assert_raises(Giraffe::Error) { Giraffe::RunState.answer_batch(state, pairs: [["q1", "One"], ["q2", "   "]]) }.message)
  end

  def test_cli_answer_flags_validate_command_and_mutual_exclusion
    assert_answer_only_flags(method(:parse_error))
    assert_equal "--batch and --answer cannot be used together",
                 parse_error("answer", "run.jsonl", "--batch", "-", "--answer", "q1=yes")
  end

  private def parse_error(*args)
    cli = Giraffe::CliOptions.new(args)
    assert_raises(Giraffe::Error) { cli.parse }.message
  end

  private def assert_answer_only_flags(parse_error)
    assert_equal "--batch requires answer", parse_error.call("status", "run.jsonl", "--batch", "-")
    assert_equal "--answer requires answer", parse_error.call("resume", "run.jsonl", "--answer", "q1=yes")
    assert_equal "--summary requires answer", parse_error.call("cancel", "run.jsonl", "--summary")
  end
end

class AnswerCliSummaryTest < Minitest::Test
  include ControlAnswerCliFixture

  def test_sequential_cli_answers_stay_waiting_until_final_question_and_support_summary
    run, ids = start_with_three_questions

    # Default JSON output remains backwards-compatible (includes full graph)
    assert_waiting_summaries(run: run, ids: ids)

    third_summary = assert_final_summary(run: run, ids: ids)
    assert_equal Giraffe::Run.load(run.path).state["revision"], third_summary["revision"]
  end

  private def assert_waiting_summaries(run:, ids:)
    raw_full = assert_full_first_answer(run: run, ids: ids)

    # --summary omits the large graph snapshot and returns concise fields
    second_summary = assert_smaller_second_answer(run: run, ids: ids, raw_full: raw_full)
    assert_partial_summary(second_summary: second_summary, ids: ids)
  end

  private def start_with_three_questions
    run = start_run
    ids = run.state.fetch("questions").map { |q| q.fetch("id") }
    assert_equal 3, ids.size
    assert_equal "waiting_for_answers", run.state["status"]
    [run, ids]
  end

  private def assert_full_first_answer(run:, ids:)
    first_full, raw_full = cli("answer", run.path, ids[0], "Developers")
    assert_equal "waiting_for_answers", first_full["status"]
    assert_equal ids.drop(1), first_full["questions"].map { |q| q["id"] }
    assert first_full.key?("graph"), "default answer output must keep full graph JSON for existing clients"
    raw_full
  end

  private def assert_smaller_second_answer(run:, ids:, raw_full:)
    second_summary, raw_summary = cli("answer", run.path, ids[1], "Ruby", "--summary")
    refute second_summary.key?("graph")
    assert_operator raw_summary.bytesize, :<, raw_full.bytesize
    second_summary
  end

  private def assert_partial_summary(second_summary:, ids:)
    assert_equal "waiting_for_answers", second_summary["status"]
    assert_equal [ids[1]], second_summary["answered"]
    assert_equal 1, second_summary["remaining_count"]
    assert_equal [ids[2]], second_summary["questions"].map { |q| q["id"] }
  end

  private def assert_final_summary(run:, ids:)
    third_summary, = cli("answer", run.path, ids[2], "Direct", "--summary")
    assert_equal "paused", third_summary["status"]
    assert_all_questions_answered(ids: ids, third_summary: third_summary)
    third_summary
  end

  private def assert_all_questions_answered(ids:, third_summary:)
    assert_equal [ids[2]], third_summary["answered"]
    assert_equal 0, third_summary["remaining_count"]
    assert_empty third_summary["questions"]
  end
end

class AnswerCliBatchReceiptTest < Minitest::Test
  include ControlAnswerCliFixture

  def test_batch_answer_via_stdin_json_writes_single_journal_revision_and_supports_request_id
    run, ids, before_revision, payload = start_batch
    args, result = submit_stdin_batch(run: run, before_revision: before_revision, payload: payload)

    assert_batch_commit(result: result, ids: ids, before_revision: before_revision)

    # Idempotent replay with same --request-id and payload returns the same summary
    assert_batch_receipt(args: args, payload: payload, result: result, ids: ids)

    # Resuming immediately advances with all 3 answers recorded
    assert_next_question(run)
  end

  private def start_batch
    run = start_run
    ids = run.state.fetch("questions").map { |q| q.fetch("id") }
    before_revision = run.state.fetch("revision")

    payload = JSON.generate(ids[0] => "Teams", ids[1] => "English", ids[2] => "Concise")
    [run, ids, before_revision, payload]
  end

  private def submit_stdin_batch(run:, before_revision:, payload:)
    args = ["answer", run.path, "--batch", "-", "--summary", "--request-id", "batch-1",
            "--expected-revision", before_revision.to_s]
    result, = cli(*args, stdin: payload)
    [args, result]
  end

  private def assert_batch_commit(result:, ids:, before_revision:)
    assert_equal "paused", result["status"]
    assert_equal ids, result["answered"]
    assert_equal 0, result["remaining_count"]
    assert_empty result["questions"]
    assert_equal before_revision + 1, result["revision"], "batch answer should append a single state journal snapshot"
  end

  private def assert_batch_receipt(args:, payload:, result:, ids:)
    replayed, = cli(*args, stdin: payload)
    assert_equal result, replayed

    # Different payload with same --request-id is rejected
    changed = JSON.generate(ids[0] => "Different", ids[1] => "English", ids[2] => "Concise")
    assert_match(/different command/, rejected(*args, stdin: changed))
  end

  private def assert_next_question(run)
    resumed, = cli("resume", run.path)
    assert_equal "waiting_for_answers", resumed["status"]
    assert_equal "Ready to proceed?", resumed.dig("questions", 0, "text")
  end
end

class AnswerCliBatchInputTest < Minitest::Test
  include ControlAnswerCliFixture

  def test_batch_answer_supports_json_file_array_and_repeated_answer_pairs
    run = start_run
    ids = run.state.fetch("questions").map { |q| q.fetch("id") }
    before_revision = run.state.fetch("revision")

    # Partial batch via JSON file (array of objects) keeps status waiting_for_answers
    assert_batch_from_file(ids: ids, run: run, before_revision: before_revision)

    # Repeated --answer ID=TEXT (preserving '=' inside value) completes the remaining question
    assert_final_answer_pair(run: run, ids: ids)
  end

  private def assert_batch_from_file(ids:, run:, before_revision:)
    partial = submit_file_batch(ids: ids, run: run)
    assert_partial_file_batch(partial: partial, ids: ids, before_revision: before_revision)
  end

  private def submit_file_batch(ids:, run:)
    batch_file = File.join(dir, "answers.json")
    File.write(batch_file, JSON.generate([{"id" => ids[0], "answer" => "Operators"},
                                          {"question_id" => ids[1], "answer" => "Ruby 3.4"}]))
    partial, = cli("answer", run.path, "--batch", batch_file, "--summary")
    partial
  end

  private def assert_partial_file_batch(partial:, ids:, before_revision:)
    assert_equal "waiting_for_answers", partial["status"]
    assert_equal [ids[0], ids[1]], partial["answered"]
    assert_equal 1, partial["remaining_count"]
    assert_equal before_revision + 1, partial["revision"]
  end

  private def assert_final_answer_pair(run:, ids:)
    final, = cli("answer", run.path, "--answer", "#{ids[2]}=tone=calm", "--summary")
    assert_equal "paused", final["status"]
    assert_equal [ids[2]], final["answered"]
    assert_equal 0, final["remaining_count"]
    assert_equal "tone=calm", Giraffe::Run.load(run.path).state.dig("answers", ids[2], "answer")
  end

  def test_invalid_batch_or_secret_leaves_run_untouched
    run = start_run
    ids = run.state.fetch("questions").map { |q| q.fetch("id") }
    before_state = run.state

    assert_rejected_payloads(run: run, ids: ids)

    assert_equal before_state, Giraffe::Run.load(run.path).state
  end

  private def assert_rejected_payloads(run:, ids:)
    reject_missing_and_sensitive_answers(run: run, ids: ids)
    assert_match(/invalid batch JSON/, rejected("answer", run.path, "--batch", "-", stdin: "{bad"))
    assert_match(/unexpected positional/, rejected("answer", run.path, ids[0], "extra", "--answer", "#{ids[1]}=ok"))
  end

  private def reject_missing_and_sensitive_answers(run:, ids:)
    assert_match(/no open question missing/,
                 rejected("answer", run.path, "--answer", "#{ids[0]}=ok", "--answer", "missing=nope"))
    assert_match(/state was not stored/,
                 rejected("answer", run.path, "--batch", JSON.generate(ids[0] => "ok", ids[1] => "ghp_#{'a' * 36}")))
  end
end
