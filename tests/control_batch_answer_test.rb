# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "securerandom"
require_relative "../lib/giraffe/control"

class ControlBatchAnswerTest < Minitest::Test
  def setup
    @tmp = Dir.mktmpdir("giraffe-batch-answer-")
    @repo = File.join(@tmp, "app")
    Dir.mkdir(@repo)
    @config = Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => @repo, "runs_dir" => File.join(@tmp, "runs"),
      "github_repo" => "example/app", "checks" => [["true"]], "spec_command" => ["ruby", "{spec}"]
    ))
    @run = Giraffe::Run.start(@config.pinned, ticket: {"id" => "GIR-88", "title" => "Batch answer", "description" => "Answer all."})
    @run.update(status: "waiting_for_answers", questions: [
      {"id" => "q1", "role" => "investigate", "text" => "Which endpoint?"},
      {"id" => "q2", "role" => "investigate", "text" => "Keep legacy header?"},
      {"id" => "q3", "role" => "investigate", "text" => "Any rate limit?"}
    ])
  end

  def teardown = FileUtils.remove_entry(@tmp)

  def test_control_batch_answer_applies_partial_and_full_batches_atomically
    control = Giraffe::Control.new(@config)
    rows_before = @run.store.read_states.size

    # Partial batch: 2 of 3 answered in one journal append; status stays waiting_for_answers.
    reply = control.call(
      "action" => "answer", "id" => @run.id, "revision" => @run.state["revision"],
      "request_id" => SecureRandom.uuid,
      "answers" => [
        {"question_id" => "q1", "answer" => "/v2/items"},
        {"question_id" => "q2", "answer" => "Yes, keep it."}
      ]
    )
    assert_equal "accepted", reply["status"]
    @run.reload!
    assert_equal rows_before + 1, @run.store.read_states.size
    assert_equal "waiting_for_answers", @run.state["status"]
    assert_equal ["q3"], @run.state["questions"].map { |q| q["id"] }
    assert_equal "/v2/items", @run.state.dig("answers", "q1", "answer")

    # Final batch: remaining question transitions status to paused in one append.
    control.call(
      "action" => "answer", "id" => @run.id, "revision" => @run.state["revision"],
      "request_id" => SecureRandom.uuid,
      "answers" => [{"question_id" => "q3", "answer" => "100 req/min"}]
    )
    @run.reload!
    assert_equal rows_before + 2, @run.store.read_states.size
    assert_equal "paused", @run.state["status"]
    assert_empty @run.state["questions"]
  end

  def test_control_run_input_rejects_invalid_and_sensitive_batch_answers
    base = {"action" => "answer", "id" => @run.id, "revision" => 1, "request_id" => SecureRandom.uuid}
    [
      base.merge("answers" => []),
      base.merge("answers" => [{"question_id" => "q1", "answer" => "ok"}], "question_id" => "q1"),
      base.merge("answers" => [{"question_id" => "q1", "answer" => "ok"}, {"question_id" => "q1", "answer" => "dup"}]),
      base.merge("answers" => [{"question_id" => "q1", "answer" => "   "}]),
      base.merge("answers" => [{"question_id" => "q1", "answer" => "ok", "extra" => 1}]),
      base.merge("answers" => [{"question_id" => "q1", "answer" => "lin_api_1234567890abcdef1234567890abcdef"}])
    ].each do |bad|
      assert_raises(Giraffe::Control::Refusal, bad.inspect) do
        Giraffe::Control::RunInput.check!(bad, commands: Giraffe::Control::RunCommands::COMMANDS)
      end
    end
  end
end
