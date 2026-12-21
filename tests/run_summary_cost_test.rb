# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/run_summary"

# RunSummary#cost_stats must not count unsettled reservations as charged spend.
class RunSummaryCostTest < Minitest::Test
  FakeRun = Struct.new(:state, keyword_init: false)

  def test_charged_usd_sums_settled_calls_while_started_reservations_appear_only_in_reserved_usd
    stats = cost_stats("finished:1" => entry(1.0, "finished"), "failed:1" => entry(0.5, "failed"), "started:1" => entry(2.0, "started"))
    assert_equal [1.5, 2.0], stats.values_at("charged_usd", "reserved_usd")
  end

  def test_ledger_spent_still_includes_the_started_reservation
    run = FakeRun.new({"runtime" => {"calls" => {"f" => entry(1.0, "finished"), "x" => entry(0.5, "failed"), "s" => entry(2.0, "started")}}})
    assert_equal 3.5, Giraffe::CallLedger.new(run).spent
  end

  def test_ledger_spent_stays_conservative_and_charged_plus_reserved_equals_it
    run = FakeRun.new({"runtime" => {"calls" => {"a" => entry(1.0, "finished"), "b" => entry(2.0, "started")}}})
    stats = Giraffe::RunSummary.new(run).send(:cost_stats, Giraffe::CallLedger.new(run), entries: Giraffe::CallLedger.new(run).entries.values)
    assert_equal [3.0, 3.0], [Giraffe::CallLedger.new(run).spent, stats["charged_usd"] + stats["reserved_usd"]]
  end

  def test_charged_usd_is_plain_zero_when_only_reservations_exist
    charged = cost_stats("started:1" => entry(0.1, "started"), "started:2" => entry(0.2, "started"))["charged_usd"]
    assert_equal "0.0", charged.to_s
  end

  private

  def entry(charge, state) = {"role" => "coder", "charge" => charge, "state" => state}

  def cost_stats(calls)
    run = FakeRun.new({"runtime" => {"calls" => calls}})
    ledger = Giraffe::CallLedger.new(run)
    Giraffe::RunSummary.new(run).send(:cost_stats, ledger, entries: ledger.entries.values)
  end
end
