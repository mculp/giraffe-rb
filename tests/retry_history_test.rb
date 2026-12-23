# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/retry_history"

# A declared loop's budget is spent by every return from its trigger to BUILD, and each retry shows its reason.
class RetryHistoryTest < Minitest::Test
  PLAN = {"loops" => [{"trigger" => "VERIFY", "target" => "BUILD", "exit" => "checks_pass", "retries" => 2}]}.freeze

  def test_remaining_budget_counts_down_to_zero_and_never_below
    events = [edge("VERIFY", seq: 1, reason: "lint failed"), edge("VERIFY", seq: 2, reason: "tests failed"), edge("VERIFY", seq: 3, reason: "again")]
    rows = Giraffe::RetryHistory.call(events, plan: PLAN)
    assert_equal [1, 0, 0], rows.map { |row| row["remaining"] }
    assert_equal ["lint failed", "tests failed", "again"], rows.map { |row| row["reason"] }
  end

  def test_a_return_without_a_reason_is_never_listed_and_still_counts_against_the_budget
    events = [edge("VERIFY", seq: 1, reason: " "), edge("CI-WATCH", seq: 2, reason: "ci red"), edge("VERIFY", seq: 3, reason: "tests failed")]
    rows = Giraffe::RetryHistory.call(events, plan: PLAN)
    assert_equal [["CI-WATCH", nil, 1], ["VERIFY", 0, 2]], rows.map { |row| [row["trigger"], row["remaining"], row["attempt"]] }
  end

  def test_bot_findings_queued_again_before_a_build_share_one_retry
    plan = {"loops" => [PLAN["loops"].first.merge("trigger" => "BOT-FEEDBACK")]}
    build = {"e" => "node", "node" => "BUILD", "phase" => "start", "seq" => 3}
    events = [edge("BOT-FEEDBACK", seq: 1, reason: "A"), edge("BOT-FEEDBACK", seq: 2, reason: "B"), build, edge("BOT-FEEDBACK", seq: 4, reason: "C")]
    assert_equal [["A", 1, 1], ["B", 1, 1], ["C", 2, 0]], Giraffe::RetryHistory.call(events, plan: plan).map { |row| row.values_at("reason", "attempt", "remaining") }
  end

  private

  def edge(from, seq:, reason:)
    {"e" => "edge", "from" => from, "to" => "BUILD", "reason" => reason, "seq" => seq}
  end
end
