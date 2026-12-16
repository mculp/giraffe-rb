# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/retry_history"

# A declared loop's budget is spent by every return from its trigger to BUILD, and each retry shows its reason.
class RetryHistoryTest < Minitest::Test
  PLAN = {"loops" => [{"trigger" => "VERIFY", "target" => "BUILD", "exit" => "checks_pass", "retries" => 2}]}.freeze

  def edge(seq, from, reason) = {"e" => "edge", "from" => from, "to" => "BUILD", "reason" => reason, "seq" => seq}

  def test_remaining_budget_counts_down_to_zero_and_never_below
    events = [edge(1, "VERIFY", "lint failed"), edge(2, "VERIFY", "tests failed"), edge(3, "VERIFY", "again")]
    rows = Giraffe::RetryHistory.call(events, plan: PLAN)
    assert_equal [1, 0, 0], rows.map { |row| row["remaining"] }
    assert_equal %w[lint\ failed tests\ failed again], rows.map { |row| row["reason"] }
  end

  def test_a_return_without_a_reason_is_never_listed_and_still_counts_against_the_budget
    events = [edge(1, "VERIFY", " "), edge(2, "CI-WATCH", "ci red"), edge(3, "VERIFY", "tests failed")]
    rows = Giraffe::RetryHistory.call(events, plan: PLAN)
    assert_equal [["CI-WATCH", nil, 1], ["VERIFY", 0, 2]], rows.map { |row| [row["trigger"], row["remaining"], row["attempt"]] }
  end
end
