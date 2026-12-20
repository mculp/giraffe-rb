# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "securerandom"
require_relative "../lib/giraffe/control"
require_relative "../lib/giraffe/observer"
require_relative "support/harness_fixture"

# A client that observes a parked run and answers at the revision it saw must not be refused because the harness
# wrote once more after parking. Genuinely stale revisions must still be refused.
class ParkRevisionRaceTest < Minitest::Test
  include HarnessFixture

  CLI = File.expand_path("../bin/giraffe", __dir__)

  def test_question_park_is_the_last_write_and_an_observed_answer_is_accepted
    run, saves = watched_run
    execute(run, data: script.merge("triage" => [{"questions" => ["Which greeting?"]}]))
    assert_parked_last(saves)
    assert_operator saves[parked_index(saves)][:elapsed], :>, 0
    assert_same_revision_twice(run)
    assert_answer_accepted(run)
  end

  def test_approval_gate_park_is_the_last_write_and_keeps_elapsed_seconds_without_a_guard
    run, saves = watched_run(workflow: approval_workflow)
    run.checkpoint("elapsed_seconds", value: 12.5)
    saves.clear
    execute(run)
    assert_parked_last(saves)
    assert_operator saves[parked_index(saves)][:elapsed], :>=, 12.5
    assert_equal "approval", run.state.fetch("questions").first["kind"]
  end

  def test_model_begin_attempt_without_a_guard_still_parks_with_elapsed_seconds
    run = start
    run.checkpoint("elapsed_seconds", value: 7.0)
    model = Giraffe::Model.new(run, runner: Giraffe::Runners::Scripted.new({}), git: git)
    model.begin_attempt("attempt-1")
    assert_operator model.park_runtime.fetch("elapsed_seconds"), :>=, 7.0
  end

  def test_build_question_park_records_its_interruption_in_the_park_write
    run, saves = watched_run
    data = script.merge("build" => [{"output" => {"questions" => ["Which file?"], "summary" => "Started"},
                                     "writes" => {"app.rb" => "puts 'half'\n"}}])
    execute(run, data: data)
    assert_parked_last(saves)
    assert saves[parked_index(saves)][:interruptions].any?, "the park write carries the interruption"
    assert_equal "questions", run.state.dig("runtime", "interruptions").values.first["reason"]
  end

  def test_a_real_mutation_after_observe_is_refused_without_applying_the_answer
    run, = parked_run
    observed = observe(run)
    run.update(note: "changed by someone else")
    message = answer_error(run, revision: observed["revision"])
    assert_match(/stale revision: expected #{observed['revision']}, current #{run.state['revision']}/, message)
    assert_equal "waiting_for_answers", Giraffe::Run.load(run.path).state["status"]
    assert_empty Giraffe::Run.load(run.path).state.fetch("answers", {})
  end

  def test_observer_offers_neither_answer_nor_approve_while_the_writer_lock_is_held
    run, = parked_run
    assert_includes observe(run)["actions"], "answer"
    File.open(File.join(run.directory, "harness.lock"), File::RDWR | File::CREAT) do |lock|
      lock.flock(File::LOCK_EX)
      actions = observe(run)["actions"]
      assert_includes actions, "cancel"
      refute_includes actions, "answer"
      refute_includes actions, "approve"
    end
  end

  def test_elapsed_seconds_survive_a_question_park_and_resume_without_loss_or_doubling
    run, = parked_run(elapsed: 40.0)
    parked = run.state.dig("runtime", "elapsed_seconds")
    assert_operator parked, :>=, 40.0
    assert_operator parked, :<, 50.0
    resumed = resume_after_answer(run)
    assert_equal "Which date?", resumed.state.dig("questions", 0, "text")
    assert_operator resumed.state.dig("runtime", "elapsed_seconds"), :>=, parked
    assert_operator resumed.state.dig("runtime", "elapsed_seconds"), :<, parked + 10.0
  end

  private

  def parked_run(elapsed: nil)
    run, saves = watched_run
    run.checkpoint("elapsed_seconds", value: elapsed) if elapsed
    execute(run, data: script.merge("triage" => [{"questions" => ["Which greeting?"]}, {"questions" => ["Which date?"]}]))
    [run, saves]
  end

  def resume_after_answer(run)
    run.answer(run.state.fetch("questions").first.fetch("id"), text: "Hello")
    resumed = Giraffe::Run.load(run.path)
    execute(resumed, data: @runner)
    resumed
  end

  def approval_workflow = {"nodes" => [workflow_node("approval", before: "BUILD", prompt: "Review the plan")], "finish" => "VERIFY"}

  # Every save of the run, in order, with the status, revision, elapsed time and interruption notes it wrote.
  def watched_run(**overrides)
    saves = []
    run = start(**overrides)
    @pinned_config = run.state.fetch("config")
    run.singleton_class.prepend(save_recorder(saves))
    [run, saves]
  end

  def save_recorder(saves)
    Module.new do
      define_method(:save!) do |*args|
        super(*args).tap { |saved| saves << save_row(saved) }
      end

      define_method(:save_row) do |saved|
        {status: saved["status"], revision: saved["revision"], elapsed: saved.dig("runtime", "elapsed_seconds").to_f,
         interruptions: saved.dig("runtime", "interruptions") || {}}
      end
    end
  end

  def parked_index(saves) = saves.rindex { |row| row[:status] == "waiting_for_answers" } || flunk("the run never parked")

  def assert_parked_last(saves)
    assert_equal saves.size - 1, parked_index(saves), "no write may follow the park: #{saves.map { |row| row.values_at(:status, :revision) }}"
  end

  def assert_same_revision_twice(run)
    first, second = Array.new(2) { observe(run)["revision"] }
    assert_equal first, second
    assert_equal run.state["revision"], first
  end

  def assert_answer_accepted(run)
    observed = observe(run)
    control(**answer_request(run, observed, revision: observed["revision"]))
    assert_empty observe(run)["questions"]
  end

  def answer_error(run, revision:)
    observed = observe(run)
    assert_raises(Giraffe::Error) { control(**answer_request(run, observed, revision: revision)) }.message
  end

  def answer_request(run, observed, revision:)
    {action: "answer", id: run.id, revision: revision, request_id: SecureRandom.uuid,
     question_id: observed["questions"].first.fetch("id"), answer: "Hello"}
  end

  def observe(run) = control(action: "observe", id: run.id).fetch("run")

  # The control CLI refuses a run whose pinned config differs from the one it is given.
  def config_file
    @config_file ||= File.join(tmp, "control.json").tap { |path| File.write(path, JSON.generate(@pinned_config.except("workflow_snapshot"))) }
  end

  def control(**fields)
    out, err, process = Open3.capture3(RbConfig.ruby, CLI, "control", "--config", config_file, stdin_data: JSON.generate(fields), chdir: tmp)
    return JSON.parse(out) if process.success?
    error = JSON.parse(err)
    raise Giraffe::Error, error.fetch("code", nil) || error.fetch("error")
  end
end
