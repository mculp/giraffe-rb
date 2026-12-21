# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/run_summary"

# RunSummary must not count unsettled reservations as charged spend.
class RunSummaryCostTest < Minitest::Test
  FakeRun = Struct.new(:state, :path, :events, :config, keyword_init: true)

  def test_charged_usd_sums_settled_calls_while_started_reservations_appear_only_in_reserved_usd
    stats = stats_for("finished:1" => entry(state: "finished", charge: 1.0), "failed:1" => entry(state: "failed", charge: 0.5), "started:1" => entry(state: "started", charge: 2.0))
    assert_equal [1.5, 2.0], stats.values_at("charged_usd", "reserved_usd")
  end

  def test_ledger_spent_stays_conservative_and_charged_plus_reserved_equals_it
    calls = {"a" => entry(state: "finished", charge: 1.0), "b" => entry(state: "started", charge: 2.0)}
    stats = stats_for(calls)
    assert_equal [3.0, 3.0], [Giraffe::CallLedger.new(run_for(calls)).spent, stats["charged_usd"] + stats["reserved_usd"]]
  end

  def test_charged_usd_is_plain_zero_when_only_reservations_exist
    charged = stats_for("s1" => entry(state: "started", charge: 0.1), "s2" => entry(state: "started", charge: 0.2))["charged_usd"]
    assert_equal "0.0", charged.to_s
  end

  def test_entries_without_a_charge_do_not_drop_the_cost_stats
    stats = stats_for("n" => {"role" => "coder", "state" => "finished"}, "s" => entry(state: "started", charge: 2.0), "f" => entry(state: "finished", charge: 1.0))
    assert_equal [1.0, 2.0], stats.values_at("charged_usd", "reserved_usd")
  end

  private

  def entry(state:, charge:) = {"role" => "coder", "charge" => charge, "state" => state}

  def run_for(calls) = FakeRun.new(state: {"kind" => "project", "runtime" => {"calls" => calls}}, path: "run.jsonl", events: [], config: {})

  def stats_for(calls) = Giraffe::RunSummary.for(run_for(calls))["stats"]
end
