# frozen_string_literal: true

require_relative "support/harness_fixture"

class HarnessCallBillingTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_runner_reporting_an_impossible_cost_keeps_its_reservation
    data = script
    data["triage"] = [{"output" => triage, "cost_usd" => -1.0}]
    run = start
    assert_match(/invalid cost/, assert_raises(Giraffe::InvalidOutput) { execute(run, data: data) }.message)
    assert_equal run.config["call_budget_usd"], spent(run)
  end

  def test_failed_call_bills_what_it_reported
    data = call_billing_prepare_fixture
    assert_failed_call_bills(data)
  end

  private def call_billing_prepare_fixture
    failure = Giraffe::Error.new("runner failed")
    failure.usage = {"cost_usd" => 0.5, "turns" => 1}
    data = script
    data["triage"] = [failure]
    data
  end

  private def assert_failed_call_bills(data)
    run = start
    assert_raises(Giraffe::Error) { execute(run, data: data) }
    assert_equal [0.5, "failed"], Giraffe::CallLedger.new(run).entries.values.first.values_at("charge", "state")
  end

  def test_run_budget_limits_later_calls_and_stops_once_spent
    runner = call_billing_read_runner
    call_billing_assert_runner(runner)
  end

  private def call_billing_read_runner
    thin = {"questions" => [], "summary" => "thin"}
    data = script
    data["triage"] = [{"output" => thin, "cost_usd" => 0.25}, {"output" => thin, "cost_usd" => 0.05}, triage]
    runner = Giraffe::Runners::Scripted.new(data)
  end

  private def call_billing_assert_runner(runner)
    run = start(run_budget_usd: 0.3005)
    assert_raises(Giraffe::InvalidOutput) { execute(run, data: runner) }
    assert_in_delta 0.0505, runner.calls.last[:budget_usd], 0.0001
    assert_match(/budget exhausted/, assert_raises(Giraffe::Error) { execute(run, data: runner) }.message)
    assert_equal 2, runner.calls.length
  end
end

class HarnessPausePrivacyTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_error_matching_the_secret_scan_still_records_the_pause
    data = script
    data["triage"] = [Giraffe::Error.new("upstream said: bad credentials ghp_#{'a' * 36}")]
    run = start
    assert_raises(Giraffe::Error) { execute(run, data: data) }
    assert_equal ["paused", "upstream said: bad credentials [REDACTED]"], Giraffe::Run.load(run.path).state.values_at("status", "error")
  end

  def test_refusal_quoting_a_key_header_split_across_lines_is_still_stored
    data = bug_script
    split = data["reproduce"][0].merge("source" => %(puts "-----BEGIN\\nPRIVATE KEY-----"; exit 3))
    assert_resume_asks_again("reproduce", data: data, refusal: RefusedResponse.new(output: split, reason: /could not reproduce/))
  end
end

class HarnessCallSchemaTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_runner_is_given_the_schema_and_limit_of_its_role
    run = start(call_budget_usd: 1.5)
    assert_raises(Giraffe::Error) { execute(run, data: {"triage" => [triage]}) }
    call = runner.calls.first
    assert_equal JSON.parse(File.read(File.join(ROOT, "schemas/triage.json"))), call[:schema]
    assert_equal 1.5, call[:budget_usd]
  end

  def test_kept_output_is_not_paid_for_again_but_is_checked_again
    runner = read_runner_for_kept_output_not_paid
    run = assert_runner_for_kept_output_not_paid(runner)
    assert_runner_for_kept_output_not_paid_2(runner: runner, run: run)
  end

  private def read_runner_for_kept_output_not_paid
    data = script
    data["investigate"][1] = Giraffe::Error.new("interrupted")
    data["investigate"] << data["investigate"][0]
    runner = Giraffe::Runners::Scripted.new(data)
  end

  private def assert_runner_for_kept_output_not_paid(runner)
    run = start(**investigating)
    assert_raises(Giraffe::Error) { execute(run, data: runner) }
    key, kept = Giraffe::CallLedger.new(run).entries.find { |_key, entry| entry["role"] == "investigate" && entry["output"] }
    run.checkpoint_entry("calls", key: key, value: kept.merge("output" => {"questions" => []}))
    run
  end

  private def assert_runner_for_kept_output_not_paid_2(runner:, run:)
    asked = runner.calls.length
    assert_match(/missing required properties: summary/, assert_raises(Giraffe::InvalidOutput) { execute(run, data: runner) }.message)
    assert_equal asked, runner.calls.length
  end
end

class HarnessCallLedgerTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_call_ledger_keeps_a_reservation_until_a_usable_bill_replaces_it
    ledger, reservation = assert_ledger
    [-1.0, Float::INFINITY, Float::NAN, nil, "1"].each do |cost|
      assert_ledger_for_call_ledger_keeps_reservation_3(ledger: ledger, reservation: reservation, cost: cost)
    end
    assert_ledger_for_call_ledger_keeps_reservation_2(ledger: ledger, reservation: reservation)
  end

  private def assert_ledger_for_call_ledger_keeps_reservation_3(ledger:, reservation:, cost:)
    ledger.failed(reservation, usage: {"cost_usd" => cost})
    assert_raises(Giraffe::InvalidOutput) { ledger.finished(reservation, usage: {"cost_usd" => cost}) }
    assert_equal 3.0, ledger.spent
  end

  private def assert_ledger_for_call_ledger_keeps_reservation_2(ledger:, reservation:)
    assert_ledger_for_call_ledger_keeps_reservation(ledger: ledger, reservation: reservation)
    assert_ledger_with_cost_usd(ledger: ledger, reservation: reservation)
  end

  private def assert_ledger
    ledger = Giraffe::CallLedger.new(start)
    reservation = ledger.reserve("key", request: triage_request, limit: 3.0)
    assert_equal 3.0, ledger.spent
    [ledger, reservation]
  end

  private def assert_ledger_for_call_ledger_keeps_reservation(ledger:, reservation:)
    ledger.failed(reservation, usage: nil)
    assert_equal 3.0, ledger.spent
    ledger.failed(reservation, usage: {"input_tokens" => 19})
    assert_equal 3.0, ledger.spent
    assert_equal 19, ledger.entries.dig(reservation, "usage", "input_tokens")
  end

  private def assert_ledger_with_cost_usd(ledger:, reservation:)
    ledger.finished(reservation, usage: {"cost_usd" => 0.5})
    assert_equal 0.5, ledger.spent
  end

  def test_call_ledger_outcomes_carry_no_charge_and_leave_with_their_attempt
    ledger, later = read_ledger
    reservation = assert_reservation(ledger: ledger, later: later)
    assert_charge(ledger: ledger, reservation: reservation)
  end

  private def triage_request(attempt: nil) = Giraffe::Model::Request.new(role: "triage", attempt: attempt, unit: "main", inputs: {}, cwd: repo, writable: false)

  private def read_ledger
    ledger = Giraffe::CallLedger.new(start)
    first = triage_request(attempt: "first")
    later = first.with(attempt: "later")
    ledger.keep("kept", request: first, output: {"questions" => []})
    [ledger, later]
  end

  private def assert_reservation(ledger:, later:)
    ledger.refuse("refused", request: later, reason: "bad token ghp_#{'a' * 36}")
    reservation = ledger.reserve("kept", request: triage_request, limit: 1.0)
    assert_equal({"questions" => []}, ledger.output("kept"))
    assert_equal "bad token [REDACTED]", ledger.refusal("refused")
    reservation
  end

  private def assert_charge(ledger:, reservation:)
    assert_equal 1.0, ledger.spent
    ledger.retire_outcomes("later")
    assert_nil ledger.output("kept")
    assert_equal "bad token [REDACTED]", ledger.refusal("refused")
    assert_equal 1.0, ledger.entries[reservation]["charge"], "what was spent stays"
  end
end

class HarnessRetriedRefusalsTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_first_reproduce_refusal_retries_once_and_reaches_plan_without_resume
    data, reproduced = retried_refusals_read_reproduced
    runner = read_runner_for_first_reproduce_refusal_retries(data: data, reproduced: reproduced)
    run, repro_calls = assert_repro_calls(runner)
    assert_repro_calls_for_first_reproduce_refusal_retries(repro_calls)
    assert_in_delta 0.35, spent(run), 0.0001
  end

  private def retried_refusals_read_reproduced
    data = bug_script
    reproduced = data["reproduce"][0]
    [data, reproduced]
  end

  private def read_runner_for_first_reproduce_refusal_retries(data:, reproduced:)
    data["reproduce"] = [
      {"output" => reproduced.merge("regression_spec" => "run ruby test/greeting_test.rb to verify"), "cost_usd" => 0.15},
      {"output" => reproduced, "cost_usd" => 0.20}
    ]
    runner = Giraffe::Runners::Scripted.new(data)
  end

  private def assert_repro_calls(runner)
    run = start_bug(run_budget_usd: 2.0)
    execute(run, data: runner)
    assert_equal "draft_pr", run.state["status"]
    repro_calls = calls_to("reproduce")
    [run, repro_calls]
  end

  private def assert_repro_calls_for_first_reproduce_refusal_retries(repro_calls)
    assert_equal 2, repro_calls.length
    assert_equal 1, calls_to("plan").length
    assert_nil refusal_in(repro_calls[0])
    assert_match(/regression_spec must be a file path/, refusal_in(repro_calls[1]))
    assert_in_delta 1.85, repro_calls[1][:budget_usd], 0.0001
  end
end

class HarnessRepeatedRefusalAccountingTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_two_refusals_in_a_row_pause_with_the_second_reason_and_resume_carries_it
    runner = runner_with_retry_usage
    assert_runner_for_two_refusals_row_pause_2(runner)
  end

  private def assert_runner_for_two_refusals_row_pause_2(runner)
    run = assert_runner_for_two_refusals_row_pause(runner)
    retried_refusals_assert_error(run: run, runner: runner)
    assert_two_refusals_row(run)
    activity, ledger = assert_activity(run)
    assert_usage(activity: activity, ledger: ledger)
  end

  private def refused_reproduction_script
    data = bug_script
    reproduced = data["reproduce"].first
    data.merge("reproduce" => refusal_attempts(reproduced))
  end

  private def refusal_attempts(reproduced)
    [
      {"output" => reproduced.merge("regression_spec" => "a b"), "cost_usd" => 0.15},
      {"output" => reproduced.merge("expected_exit" => 7), "cost_usd" => 0.20},
      {"output" => reproduced, "cost_usd" => 0.10}
    ]
  end

  private def runner_with_retry_usage
    runner = Giraffe::Runners::Scripted.new(refused_reproduction_script)
    original = runner.method(:call)
    report_usage = method(:record_retry_usage)
    runner.define_singleton_method(:call) { |task| report_usage.call(original.call(task)) }
    runner
  end

  private def record_retry_usage(result)
    result["usage"].merge!("input_tokens" => 12, "output_tokens" => 7, "cache_read_input_tokens" => 2)
    result
  end

  private def assert_runner_for_two_refusals_row_pause(runner)
    run = start_bug(run_budget_usd: 2.0)
    error = assert_raises(Giraffe::InvalidOutput) { execute(run, data: runner) }
    assert_match(/could not reproduce/, error.message)
    assert_equal "paused", run.state["status"]
    run
  end

  private def retried_refusals_assert_error(run:, runner:)
    assert_match(/could not reproduce/, run.state["error"])
    assert_equal 2, calls_to("reproduce").length
    assert_match(/not a command or filter/, refusal_in(calls_to("reproduce")[1]))
    assert_in_delta 0.35, spent(run), 0.0001

    execute(Giraffe::Run.load(run.path), data: runner)
  end

  private def assert_two_refusals_row(run)
    repro_calls = calls_to("reproduce")
    assert_equal 3, repro_calls.length
    assert_match(/could not reproduce/, refusal_in(repro_calls[2]))
    assert_equal "draft_pr", Giraffe::Run.load(run.path).state["status"]
    assert_in_delta 0.45, spent(Giraffe::Run.load(run.path)), 0.0001
  end

  private def assert_activity(run)
    reopened = Giraffe::Run.load(run.path)
    activity = reopened.events.select { |event| %w[refusal pause resume].include?(event["e"]) }
    assert_equal %w[refusal refusal pause resume], activity.map { |event| event.fetch("e") }
    ledger = Giraffe::CallLedger.new(reopened).entries
    [activity, ledger]
  end

  private def assert_usage(activity:, ledger:)
    first, second = activity.first(2).map { |event| event.fetch("call_id") }
    assert_equal first, ledger.fetch(second).fetch("retry_of")
    third = ledger.values.find { |call| call["retry_of"] == second }
    assert_equal [12, 7, 2], third.fetch("usage").values_at("input_tokens", "output_tokens", "cache_read_input_tokens")
  end
end

class HarnessWriterIdentityBillingTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_writer_that_commits_is_stopped_and_still_billed
    assert_billed_identity_change do |cwd|
      File.write(File.join(cwd, "app.rb"), "puts 'behind'\n")
      [["add", "-A"], ["-c", "core.hooksPath=/dev/null", "commit", "-qm", "behind the harness"]]
    end
  end

  def test_writer_that_repoints_origin_is_stopped_and_still_billed
    assert_billed_identity_change { [["remote", "set-url", "origin", "/tmp/elsewhere.git"]] }
  end

  def test_writer_that_repoints_its_push_url_is_stopped_and_still_billed
    assert_billed_identity_change { [["remote", "set-url", "--push", "origin", "/tmp/elsewhere.git"]] }
  end

  def test_writer_that_switches_branch_is_stopped_and_still_billed
    assert_billed_identity_change { [["switch", "-qc", "elsewhere"]] }
  end

  def test_writer_that_resets_is_stopped_and_still_billed
    assert_billed_identity_change { |cwd| [["reset", "-q", git.call(cwd, "commit-tree", "HEAD^{tree}", "-m", "elsewhere")]] }
  end

  def test_writer_that_pushes_is_stopped_and_still_billed
    assert_billed_identity_change { [["-c", "core.hooksPath=/dev/null", "push", "-q", "origin", "HEAD"]] }
  end

  def test_writer_that_tags_is_stopped_and_still_billed
    assert_billed_identity_change { [["tag", "elsewhere"]] }
  end

  def test_writer_that_edits_git_config_is_stopped_and_still_billed
    assert_billed_identity_change { [["config", "core.hooksPath", "/tmp/elsewhere"]] }
  end

  def test_writer_that_adds_a_hook_is_stopped_and_still_billed
    assert_billed_identity_change do |cwd|
      File.write(File.join(git.common(cwd), "hooks", "pre-push"), "#!/bin/sh\n")
      []
    end
  end

  private

  def assert_billed_identity_change(&change)
    data = script.merge("build" => [writer_with_identity_change(change)])
    run = start
    assert_match(/writer changed git state outside the harness .+; its batch is refused/, assert_raises(Giraffe::Error) { execute(run, data: data) }.message)
    assert_in_delta 0.4, spent(run)
    assert_empty github.calls
  end

  def writer_with_identity_change(change)
    lambda do |request|
      change.call(request[:cwd]).each { |args| git.call(request[:cwd], *args) }
      {"output" => {"questions" => [], "summary" => "Done"}, "cost_usd" => 0.4}
    end
  end
end

class HarnessUnsandboxedWriterGuardTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_build_sandbox_off_still_refuses_writer_commit
    assert_unsandboxed_refused do |cwd|
      File.write(File.join(cwd, "app.rb"), "puts 'x'\n")
      [["add", "-A"], ["-c", "core.hooksPath=/dev/null", "commit", "-qm", "sneaky"]]
    end
  end

  def test_build_sandbox_off_still_refuses_writer_push
    assert_unsandboxed_refused { [["-c", "core.hooksPath=/dev/null", "push", "-q", "origin", "HEAD"]] }
  end

  def test_build_sandbox_off_still_refuses_writer_branch_switch
    assert_unsandboxed_refused { [["switch", "-qc", "sneaky"]] }
  end

  def test_build_sandbox_off_still_refuses_writer_git_config_edit
    assert_unsandboxed_refused { [["config", "core.hooksPath", "/tmp/sneaky"]] }
  end

  def test_build_sandbox_off_still_refuses_writer_hook_addition
    assert_unsandboxed_refused do |cwd|
      File.write(File.join(git.common(cwd), "hooks", "pre-commit"), "#!/bin/sh\n")
      []
    end
  end

  private

  def assert_unsandboxed_refused(&change)
    run = start(build_sandbox: "off")
    data = script.merge("build" => [unsandboxed_writer(change)])
    error = assert_raises(Giraffe::Error) { execute(run, data: data) }
    assert_match(/writer changed git state outside the harness .+; its batch is refused/, error.message)
    assert_empty github.calls
  end

  def unsandboxed_writer(change)
    lambda do |request|
      change.call(request[:cwd]).each { |args| git.call(request[:cwd], *args) }
      {"output" => {"questions" => [], "summary" => "Done"}, "cost_usd" => 0.2}
    end
  end
end
