# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "stringio"
require "tmpdir"
require_relative "../lib/giraffe/cli"
require_relative "../lib/giraffe/run_state"

class AnswerCliTest < Minitest::Test
  CLI = File.expand_path("../bin/giraffe", __dir__)

  def setup
    @dir = Dir.mktmpdir("giraffe answer ")
    @repo = File.join(@dir, "app")
    @root = File.join(@dir, "runs")
    @script = File.join(@dir, "script.json")
    @config = File.join(@dir, "config.json")
    @ticket = File.join(@dir, "ticket.json")
    Dir.mkdir(@repo)
    git("init", "-b", "main")
    git("-c", "user.name=Test", "-c", "user.email=test@example.org", "-c", "core.hooksPath=/dev/null",
        "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-m", "base")
    git("remote", "add", "origin", File.join(@dir, "offline.git"))
    File.write(@ticket, JSON.generate(id: "DEMO-82", title: "Clarify questions", description: "Need multiple answers"))
    File.write(@script, JSON.generate(triage: [{questions: ["Who is the audience?", "Which language?", "Which tone?"]},
                                               {questions: ["Ready to proceed?"]}]))
    File.write(@config, JSON.generate(repo: @repo, runs_dir: @root, base: "main", store: "local",
                                      github_repo: "example/app", runner: "scripted", script: @script,
                                      checks: [["true"]], spec_command: ["ruby", "{spec}"]))
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def git(*args)
    text, status = Open3.capture2e("git", *args, chdir: @repo)
    raise text unless status.success?
  end

  def raw(*args, stdin: nil)
    Open3.capture3(RbConfig.ruby, CLI, *args, chdir: @dir, stdin_data: stdin)
  end

  def cli(*args, stdin: nil)
    out, err, status = raw(*args, stdin: stdin)
    assert status.success?, err
    [JSON.parse(out), out]
  end

  def rejected(*args, stdin: nil)
    out, err, status = raw(*args, stdin: stdin)
    refute status.success?, out
    JSON.parse(err).fetch("error")
  end

  def start_run
    parsed, = cli("start", "--config", @config, "--ticket-file", @ticket)
    Giraffe::Run.load(parsed.fetch("path"))
  end

  def test_run_state_keeps_waiting_for_answers_until_final_question_is_answered
    q1 = {"id" => "q1", "text" => "First?"}
    q2 = {"id" => "q2", "text" => "Second?"}
    q3 = {"id" => "q3", "text" => "Third?"}
    state = {"status" => "waiting_for_answers", "questions" => [q1, q2, q3], "answers" => {}, "error" => nil}

    first = Giraffe::RunState.answer(state, id: "q1", text: "One")
    assert_equal "waiting_for_answers", first[:status]
    assert_equal [q2, q3], first[:questions]

    state = state.merge(first.transform_keys(&:to_s))
    second = Giraffe::RunState.answer(state, id: "q2", text: "Two")
    assert_equal "waiting_for_answers", second[:status]
    assert_equal [q3], second[:questions]

    state = state.merge(second.transform_keys(&:to_s))
    third = Giraffe::RunState.answer(state, id: "q3", text: "Three")
    assert_equal "paused", third[:status]
    assert_empty third[:questions]
    assert_equal %w[q1 q2 q3], third[:answers].keys
  end

  def test_run_state_answer_batch_is_atomic_and_tracks_remaining_status
    q1 = {"id" => "q1", "text" => "First?"}
    q2 = {"id" => "q2", "text" => "Second?"}
    q3 = {"id" => "q3", "text" => "Third?"}
    state = {"status" => "waiting_for_answers", "questions" => [q1, q2, q3], "answers" => {}, "error" => nil}

    partial = Giraffe::RunState.answer_batch(state, pairs: [["q1", "One"], ["q2", "Two"]])
    assert_equal "waiting_for_answers", partial[:status]
    assert_equal [q3], partial[:questions]
    assert_equal %w[q1 q2], partial[:answers].keys

    complete = Giraffe::RunState.answer_batch(state, pairs: [["q1", "One"], ["q2", "Two"], ["q3", "Three"]])
    assert_equal "paused", complete[:status]
    assert_empty complete[:questions]

    assert_match(/duplicate question q1/, assert_raises(Giraffe::Error) { Giraffe::RunState.answer_batch(state, pairs: [["q1", "One"], ["q1", "Again"]]) }.message)
    assert_match(/no open question missing/, assert_raises(Giraffe::Error) { Giraffe::RunState.answer_batch(state, pairs: [["q1", "One"], ["missing", "Two"]]) }.message)
    assert_match(/cannot be empty/, assert_raises(Giraffe::Error) { Giraffe::RunState.answer_batch(state, pairs: [["q1", "One"], ["q2", "   "]]) }.message)
  end

  def test_cli_answer_flags_validate_command_and_mutual_exclusion
    parse_error = lambda do |*args|
      cli_obj = Giraffe::Cli.new(args)
      assert_raises(Giraffe::Error) { cli_obj.send(:parse) }.message
    end

    assert_equal "--batch requires answer", parse_error.call("status", "run.jsonl", "--batch", "-")
    assert_equal "--answer requires answer", parse_error.call("resume", "run.jsonl", "--answer", "q1=yes")
    assert_equal "--summary requires answer", parse_error.call("cancel", "run.jsonl", "--summary")
    assert_equal "--batch and --answer cannot be used together",
                 parse_error.call("answer", "run.jsonl", "--batch", "-", "--answer", "q1=yes")
  end

  def test_sequential_cli_answers_stay_waiting_until_final_question_and_support_summary
    run = start_run
    ids = run.state.fetch("questions").map { |q| q.fetch("id") }
    assert_equal 3, ids.size
    assert_equal "waiting_for_answers", run.state["status"]

    # Default JSON output remains backwards-compatible (includes full graph)
    first_full, raw_full = cli("answer", run.path, ids[0], "Developers")
    assert_equal "waiting_for_answers", first_full["status"]
    assert_equal ids.drop(1), first_full["questions"].map { |q| q["id"] }
    assert first_full.key?("graph"), "default answer output must keep full graph JSON for existing clients"

    # --summary omits the large graph snapshot and returns concise fields
    second_summary, raw_summary = cli("answer", run.path, ids[1], "Ruby", "--summary")
    refute second_summary.key?("graph")
    assert_operator raw_summary.bytesize, :<, raw_full.bytesize
    assert_equal "waiting_for_answers", second_summary["status"]
    assert_equal [ids[1]], second_summary["answered"]
    assert_equal 1, second_summary["remaining_count"]
    assert_equal [ids[2]], second_summary["questions"].map { |q| q["id"] }

    third_summary, = cli("answer", run.path, ids[2], "Direct", "--summary")
    assert_equal "paused", third_summary["status"]
    assert_equal [ids[2]], third_summary["answered"]
    assert_equal 0, third_summary["remaining_count"]
    assert_empty third_summary["questions"]
    assert_equal Giraffe::Run.load(run.path).state["revision"], third_summary["revision"]
  end

  def test_batch_answer_via_stdin_json_writes_single_journal_revision_and_supports_request_id
    run = start_run
    ids = run.state.fetch("questions").map { |q| q.fetch("id") }
    before_revision = run.state.fetch("revision")

    payload = JSON.generate(ids[0] => "Teams", ids[1] => "English", ids[2] => "Concise")
    args = ["answer", run.path, "--batch", "-", "--summary", "--request-id", "batch-1",
            "--expected-revision", before_revision.to_s]
    result, = cli(*args, stdin: payload)

    assert_equal "paused", result["status"]
    assert_equal ids, result["answered"]
    assert_equal 0, result["remaining_count"]
    assert_empty result["questions"]
    assert_equal before_revision + 1, result["revision"], "batch answer should append a single state journal snapshot"

    # Idempotent replay with same --request-id and payload returns the same summary
    replayed, = cli(*args, stdin: payload)
    assert_equal result, replayed

    # Different payload with same --request-id is rejected
    changed = JSON.generate(ids[0] => "Different", ids[1] => "English", ids[2] => "Concise")
    assert_match(/different command/, rejected(*args, stdin: changed))

    # Resuming immediately advances with all 3 answers recorded
    resumed, = cli("resume", run.path)
    assert_equal "waiting_for_answers", resumed["status"]
    assert_equal "Ready to proceed?", resumed.dig("questions", 0, "text")
  end

  def test_batch_answer_supports_json_file_array_and_repeated_answer_pairs
    run = start_run
    ids = run.state.fetch("questions").map { |q| q.fetch("id") }
    before_revision = run.state.fetch("revision")

    # Partial batch via JSON file (array of objects) keeps status waiting_for_answers
    batch_file = File.join(@dir, "answers.json")
    File.write(batch_file, JSON.generate([{"id" => ids[0], "answer" => "Operators"},
                                          {"question_id" => ids[1], "answer" => "Ruby 3.4"}]))
    partial, = cli("answer", run.path, "--batch", batch_file, "--summary")
    assert_equal "waiting_for_answers", partial["status"]
    assert_equal [ids[0], ids[1]], partial["answered"]
    assert_equal 1, partial["remaining_count"]
    assert_equal before_revision + 1, partial["revision"]

    # Repeated --answer ID=TEXT (preserving '=' inside value) completes the remaining question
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

    assert_match(/no open question missing/,
                 rejected("answer", run.path, "--answer", "#{ids[0]}=ok", "--answer", "missing=nope"))
    assert_match(/state was not stored/,
                 rejected("answer", run.path, "--batch", JSON.generate(ids[0] => "ok", ids[1] => "ghp_#{'a' * 36}")))
    assert_match(/invalid batch JSON/, rejected("answer", run.path, "--batch", "-", stdin: "{bad"))
    assert_match(/unexpected positional/, rejected("answer", run.path, ids[0], "extra", "--answer", "#{ids[1]}=ok"))

    assert_equal before_state, Giraffe::Run.load(run.path).state
  end
end
