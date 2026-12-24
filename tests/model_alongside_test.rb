# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "../lib/giraffe/harness"
require_relative "support/core_model_runner_fixture"
require_relative "support/threaded_calls_fixture"

# Two calls at once through one Model: what each is allowed, billed and told matches asking in turn.
class ModelAlongsideTest < Minitest::Test
  include CoreModelRunnerFixture
  include ThreadedCallsFixture

  def test_each_call_starts_before_the_other_ends
    assert_equal [REVIEW, SPEC_AUDIT], both(model(start, runner: meeting_runner))
  end

  def test_two_calls_at_once_save_the_time_of_one
    together, alone = [true, false].map { |concurrent| seconds { both(model(start, runner: audits(review: 0.6, spec_audit: 0.6, concurrent: concurrent))) } }
    assert_operator together, :<, alone - 0.3
  end

  def test_the_answers_belong_to_the_calls_that_asked_whichever_ends_first
    [{review: 0.1, spec_audit: 0}, {review: 0, spec_audit: 0.1}].each do |delays|
      assert_equal [REVIEW, SPEC_AUDIT], both(model(start, runner: audits(**delays)))
    end
  end

  def test_the_two_calls_share_what_is_left_of_the_budget
    run, runner = start(run_budget_usd: 3.0, call_budget_usd: 3.0), audits(review: 0, spec_audit: 0)
    both(model(run, runner: runner))
    assert_equal({"spec_audit" => 1.5, "review" => 1.5}, runner.limits)
    assert_in_delta 0.5, Giraffe::CallLedger.new(run).spent
  end

  def test_too_little_budget_or_too_few_calls_left_means_asking_in_turn
    [{run_budget_usd: 1.9, call_budget_usd: 1.5}, {max_model_calls: 2}].each do |limits|
      assert_empty started_early(limits), "#{limits} leaves no room for an early call"
    end
    assert_empty started_early({max_run_seconds: 10}, elapsed: 11.0), "no time left for an early call"
    assert_equal ["spec_audit"], started_early({})
  end

  def test_an_early_answer_that_is_refused_is_asked_for_once_more
    runner = audits(spec_audit: 0)
    auditor, seen = model(start, runner: runner), 0
    accept = ->(_) { (seen += 1) == 1 ? raise(Giraffe::InvalidOutput, "try again") : :accepted }
    assert_equal :accepted, auditor.alongside(asked("spec_audit")) { auditor.call(asked("spec_audit"), &accept) }
    assert_equal [2, 2, 2], [seen, auditor.paid_calls, runner.tasks.size]
  end

  def test_an_early_answer_is_not_used_once_the_run_is_out_of_time
    run, clock = start(max_run_seconds: 10), [0.0]
    auditor = model(run, runner: audits(spec_audit: 0), guard: Giraffe::RunGuard.new(run, clock: -> { clock.last }))
    error = assert_raises(Giraffe::RunLimitExceeded) { auditor.alongside(asked("spec_audit")) { clock.push(11.0) && auditor.call(asked("spec_audit")) } }
    assert_match(/stopped at spec_audit: reached max_run_seconds/, error.message)
    assert_equal ["spec_audit"], ended(run).map(&:first)
  end

  def test_a_retry_that_outwaits_the_deadline_is_never_paid_for
    run, clock = start(max_run_seconds: 10, run_budget_usd: 3.0, call_budget_usd: 3.0), [0.0]
    runner = ThreadedRunner.new(costs: {"review" => 1.4995}, review: slow(REVIEW, delay: 0), spec_audit: ->(_) { sleep(0.25) && clock.push(11.0) && SPEC_AUDIT })
    auditor = model(run, runner: runner, guard: Giraffe::RunGuard.new(run, clock: -> { clock.last }))
    assert_match(/stopped at review: reached max_run_seconds/, assert_raises(Giraffe::RunLimitExceeded) { refused_once(auditor) }.message)
    assert_equal %w[review spec_audit], ended(run).map(&:first)
  end

  def test_a_retry_is_budgeted_after_the_early_call_is_billed_and_its_answer_is_kept
    [0, 0.25].each do |delay|
      runner = audits(review: 0.05, spec_audit: delay, costs: {"review" => 1.4995})
      assert_equal [:accepted, SPEC_AUDIT], refused_once(model(start(run_budget_usd: 3.0, call_budget_usd: 3.0), runner: runner))
      assert_in_delta 1.2505, runner.limits["review"]
    end
  end

  def test_a_kept_answer_is_replayed_without_an_early_call
    run, runner = start, audits(spec_audit: 0)
    _, again = Array.new(2) { model(run, runner: runner) }.tap { |first, _| first.call(asked("spec_audit")) }
    assert_equal SPEC_AUDIT, again.alongside(asked("spec_audit")) { again.call(asked("spec_audit")) }
    assert_equal [0, 1], [again.paid_calls, runner.tasks.size]
  end

  def test_an_early_failure_waits_for_its_own_call
    run = start
    runner = ThreadedRunner.new(review: slow(REVIEW), spec_audit: ->(_) { raise Giraffe::CommandLimit, "timed out" })
    assert_equal "timed out", assert_raises(Giraffe::CommandLimit) { both(model(run, runner: runner)) }.message
    assert_equal [["review", nil], ["spec_audit", "failed"]], ended(run)
  end

  def test_a_fatal_error_ends_the_early_command_before_it_is_passed_on
    assert_ends_early_command(Giraffe::RunLimitExceeded)
    assert_ends_early_command(Giraffe::CommandLimit)
  end

  def test_an_interrupt_ends_the_early_command_before_it_is_passed_on
    assert_ends_early_command(Interrupt)
  end

  def test_a_stopped_thread_leaves_other_commands_alone
    Giraffe::Command.stop(Thread.new {}.join)
    assert_equal 0, Giraffe::Command.new.capture(["true"], cwd: tmp)["status"]
  end

  private

  # The roles whose reservations exist once the block runs, before anything in it asks.
  def started_early(limits, elapsed: 0.0)
    run, clock = start(**limits), [0.0]
    guard = Giraffe::RunGuard.new(run, clock: -> { clock.last })
    clock.push(elapsed)
    model(run, runner: audits(spec_audit: 0), guard: guard).alongside(asked("spec_audit")) { ended(run).map(&:first) }
  end

  def assert_ends_early_command(kind)
    pid_file = File.join(tmp, "#{kind.name.split('::').last}.pid")
    auditor = model(run = start, runner: ThreadedRunner.new(spec_audit: ->(_) { sleeping_command(pid_file) }))
    assert_raises(kind) { auditor.alongside(asked("spec_audit")) { await(pid_file) && raise(kind, "stop") } }
    assert_raises(Errno::ESRCH) { Process.kill(0, Integer(File.read(pid_file))) }
    assert_equal [["spec_audit", "interrupted"]], ended(run)
  end
end

# Every save reads the state it writes back, so writers on several threads must not undo each other.
class SharedLedgerTest < Minitest::Test
  include CoreModelRunnerFixture
  include ThreadedCallsFixture

  def test_threads_writing_one_ledger_lose_nothing_and_leave_a_readable_journal
    run = start(run_budget_usd: 1000.0)
    ledger = Giraffe::CallLedger.new(run)
    in_threads(6) { |writer| 10.times { |n| settle(ledger, writer: writer, number: n) && run.checkpoint_entry("notes", key: "#{writer}-#{n}", value: n) } }
    assert_ledger(Giraffe::Run.load(run.path))
  end

  private

  def assert_ledger(run)
    ledger = Giraffe::CallLedger.new(run)
    assert_equal({"finished" => 60}, ledger.entries.values.map { |entry| entry["state"] }.tally)
    assert_equal [60, 30.0], [run.state.dig("runtime", "notes").size, ledger.spent]
    revisions = Giraffe::LocalStore.read_states(run.path).map { |row| row["revision"] }
    assert_equal (1..revisions.size).to_a, revisions
  end
end
