# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/control"
require_relative "../lib/giraffe/observer"
require_relative "support/harness_fixture"
require_relative "support/park_race_saves"
require_relative "support/park_race_client"

# A client that observes a parked run and answers at the revision it saw must not be refused because the harness
# wrote once more after parking. Genuinely stale revisions must still be refused.
class ParkRevisionRaceTest < Minitest::Test
  include HarnessFixture
  include ParkRaceSaves
  include ParkRaceClient

  def test_question_park_is_the_last_write_and_an_observed_answer_is_accepted
    run, saves = parked_run
    assert_parked_last(saves)
    assert_operator saves[parked_index(saves)][:elapsed], :>, 0
    assert_same_revision_twice(run)
    assert_answer_accepted(run)
  end

  def test_approval_gate_park_is_the_last_write_and_carries_the_time_spent_up_to_the_park
    run, saves = spent_run(12.5, workflow: approval_workflow)
    execute(run, run_guard: Giraffe::RunGuard.new(run, clock: advancing_clock))
    assert_parked_last(saves)
    assert_operator saves[parked_index(saves)][:elapsed], :>, saves[parked_index(saves) - 1][:elapsed]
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
    execute(run, data: script.merge("build" => [build_question]))
    assert_parked_last(saves)
    assert saves[parked_index(saves)][:interruptions].any?, "the park write carries the interruption"
    assert_equal "questions", run.state.dig("runtime", "interruptions").values.first["reason"]
  end

  def test_a_real_mutation_after_observe_is_refused_without_applying_the_answer
    run, = parked_run
    observed = observe(run)
    run.update(note: "changed by someone else")
    assert_match(/stale revision: expected #{observed['revision']}, current #{run.state['revision']}/, answer_error(run, revision: observed["revision"]))
    assert_unanswered(run)
  end

  def test_observer_offers_neither_answer_nor_approve_while_the_writer_lock_is_held
    run, = parked_run
    assert_includes observe(run)["actions"], "answer"
    with_writer_lock(run) { assert_cancel_only(observe(run)["actions"]) }
  end

  def test_elapsed_seconds_survive_a_question_park_and_resume_without_loss_or_doubling
    run, = parked_run(elapsed: 40.0)
    parked = run.state.dig("runtime", "elapsed_seconds")
    assert_operator parked, :>=, 40.0
    assert_operator parked, :<, 50.0
    assert_elapsed_between(resume_after_answer(run), parked: parked)
  end

  private

  def parked_run(elapsed: nil)
    run, saves = watched_run
    run.checkpoint("elapsed_seconds", value: elapsed) if elapsed
    execute(run, data: script.merge("triage" => [{"questions" => ["Which greeting?"]}, {"questions" => ["Which date?"]}]))
    [run, saves]
  end

  def spent_run(seconds, **overrides)
    run, saves = watched_run(**overrides)
    run.checkpoint("elapsed_seconds", value: seconds)
    [run, saves.clear]
  end

  def resume_after_answer(run)
    run.answer(run.state.fetch("questions").first.fetch("id"), text: "Hello")
    Giraffe::Run.load(run.path).tap { |resumed| execute(resumed, data: runner) }
  end

  def assert_elapsed_between(resumed, parked:)
    assert_equal "Which date?", resumed.state.dig("questions", 0, "text")
    assert_operator resumed.state.dig("runtime", "elapsed_seconds"), :>=, parked
    assert_operator resumed.state.dig("runtime", "elapsed_seconds"), :<, parked + 10.0
  end

  def assert_unanswered(run)
    assert_equal "waiting_for_answers", Giraffe::Run.load(run.path).state["status"]
    assert_empty Giraffe::Run.load(run.path).state.fetch("answers", {})
  end

  def assert_cancel_only(actions)
    assert_includes actions, "cancel"
    refute_includes actions, "answer"
    refute_includes actions, "approve"
  end

  def with_writer_lock(run)
    File.open(File.join(run.directory, "harness.lock"), File::RDWR | File::CREAT) do |lock|
      lock.flock(File::LOCK_EX)
      yield
    end
  end

  # Each reading is a minute later than the last, so a park that omits the time spent shows an older figure.
  def advancing_clock
    now = 0.0
    -> { now += 60.0 }
  end

  def build_question
    lambda do |request|
      File.write(File.join(request[:cwd], "app.rb"), "puts 'half'\n")
      {"output" => {"questions" => ["Which file?"]}}
    end
  end

  def approval_workflow = {"nodes" => [workflow_node("approval", before: "BUILD", prompt: "Review the plan")], "finish" => "VERIFY"}
end
