# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "securerandom"
require_relative "../lib/giraffe/control"

class ControlBatchAnswerTest < Minitest::Test
  def setup
    @tmp = Dir.mktmpdir("giraffe-batch-answer-")
    prepare_repo
    @config = run_config
    @fixture_run = Giraffe::Run.start(config.pinned, ticket: {"id" => "GIR-88", "title" => "Batch answer", "description" => "Answer all."})
    open_questions
  end

  private def prepare_repo
    @repo = File.join(tmp, "app")
    Dir.mkdir(repo)
  end

  private def run_config
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => repo, "runs_dir" => File.join(tmp, "runs"),
      "github_repo" => "example/app", "checks" => [["true"]], "spec_command" => ["ruby", "{spec}"]
    ))
  end

  private def open_questions
    fixture_run.update(status: "waiting_for_answers", questions: [
      {"id" => "q1", "role" => "investigate", "text" => "Which endpoint?"},
      {"id" => "q2", "role" => "investigate", "text" => "Keep legacy header?"},
      {"id" => "q3", "role" => "investigate", "text" => "Any rate limit?"}
    ])
  end

  def teardown = FileUtils.remove_entry(tmp)

  def test_control_batch_answer_applies_partial_and_full_batches_atomically
    control = Giraffe::Control.new(config)
    rows_before = fixture_run.store.read_states.size
    assert_partial_batch(control, rows_before: rows_before)
    submit_batch(control, answers: [{"question_id" => "q3", "answer" => "100 req/min"}])
    assert_final_answers(rows_before)
  end

  private def assert_partial_batch(control, rows_before:)
    answers = [{"question_id" => "q1", "answer" => "/v2/items"}, {"question_id" => "q2", "answer" => "Yes, keep it."}]
    assert_equal "accepted", submit_batch(control, answers: answers)["status"]
    assert_partial_answers(rows_before)
  end

  private def submit_batch(control, answers:)
    control.call("action" => "answer", "id" => fixture_run.id, "revision" => fixture_run.state["revision"],
                 "request_id" => SecureRandom.uuid, "answers" => answers)
  end

  private def assert_partial_answers(rows_before)
    fixture_run.reload!
    assert_equal rows_before + 1, fixture_run.store.read_states.size
    assert_equal "waiting_for_answers", fixture_run.state["status"]
    assert_equal ["q3"], fixture_run.state["questions"].map { |q| q["id"] }
    assert_equal "/v2/items", fixture_run.state.dig("answers", "q1", "answer")
  end

  private def assert_final_answers(rows_before)
    fixture_run.reload!
    assert_equal rows_before + 2, fixture_run.store.read_states.size
    assert_equal "paused", fixture_run.state["status"]
    assert_empty fixture_run.state["questions"]
  end

  def test_control_run_input_rejects_invalid_and_sensitive_batch_answers
    base = {"action" => "answer", "id" => fixture_run.id, "revision" => 1, "request_id" => SecureRandom.uuid}
    invalid_fields.each { |fields| assert_refused(base.merge(fields)) }
  end

  private def assert_refused(bad)
    assert_raises(Giraffe::Control::Refusal, bad.inspect) do
      Giraffe::Control::RunInput.check!(bad, commands: Giraffe::Control::RunCommands::COMMANDS)
    end
  end

  INVALID_FIELDS = [
      {"answers" => []},
      {"answers" => [{"question_id" => "q1", "answer" => "ok"}], "question_id" => "q1"},
      {"answers" => [{"question_id" => "q1", "answer" => "ok"}, {"question_id" => "q1", "answer" => "dup"}]},
      {"answers" => [{"question_id" => "q1", "answer" => "   "}]},
      {"answers" => [{"question_id" => "q1", "answer" => "ok", "extra" => 1}]},
      {"answers" => [{"question_id" => "q1", "answer" => "lin_api_1234567890abcdef1234567890abcdef"}]},].freeze

  private def invalid_fields = INVALID_FIELDS

  private

  attr_reader :config, :repo, :fixture_run, :tmp
end
