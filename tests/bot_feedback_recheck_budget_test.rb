# frozen_string_literal: true

require_relative "support/harness_fixture"
require_relative "support/feedback_recheck_fixture"

# A re-check that finds something new replaces the queued repair, so a declared loop pays for it once.
class BotFeedbackRecheckBudgetTest < Minitest::Test
  include HarnessFixture
  include FeedbackRecheckFixture

  def test_a_replaced_finding_no_build_began_costs_one_retry
    run = one_retry_run.tap { resolve_all }
    transport.add_thread("LATE", body: "🔴 **Something else**")
    resumed = resume(run)
    assert_equal ["delivered", 2, 3], [resumed.state["status"], *attempts(resumed, nodes: %w[BUILD BOT-FEEDBACK])]
    assert_equal [["LATE"], [0, 0]], [build_evidence, retries(resumed)]
  end

  def test_a_finding_after_the_one_repair_still_exhausts_the_budget
    run = one_retry_run
    @unfixable = true
    assert_match(/exhausted its retry budget of 1/, assert_raises(PrGraph::ContractError, Giraffe::Error) { resume(run) }.message)
    assert_equal [2], attempts(run)
  end

  private

  def one_retry_run = stopped_run(loops: [{"trigger" => "BOT-FEEDBACK", "target" => "BUILD", "exit" => "no_open_findings", "retries" => 1}])
  def retries(run) = Giraffe::RetryHistory.call(run.events, plan: run.state.dig("config", "workflow_snapshot")).map { |row| row["remaining"] }
end
