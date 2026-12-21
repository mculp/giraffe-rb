# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/pr_graph/contracts/repro_plan"

# Pins that PLAN reports every repro clause missing from VERIFY at once.
class ReproPlanTest < Minitest::Test
  class Rejected < StandardError; end

  class FakeChecks
    def fail!(message) = raise(Rejected, message)
  end

  SUFFIX = "must be planned for VERIFY so the repro is re-run against the candidate"

  def test_all_clauses_planned_for_verify_pass
    validate(ids: %w[c1 c2], coverage: [planned("c1"), planned("c2")])
  end

  def test_one_missing_clause_uses_the_singular_message
    error = rejection(ids: %w[c1 c2], coverage: [planned("c1")])
    assert_equal "repro clause c2 #{SUFFIX}", error.message
  end

  def test_several_missing_clauses_are_listed_together_in_order
    error = rejection(ids: %w[c1 c2 c3], coverage: [planned("c3")])
    assert_equal "repro clauses c1, c2 #{SUFFIX}", error.message
  end

  def test_a_clause_planned_for_another_node_is_flagged
    error = rejection(ids: %w[c1 c2], coverage: [planned("c1", node: "IMPLEMENT"), planned("c2")])
    assert_equal "repro clause c1 #{SUFFIX}", error.message
  end

  def test_a_clause_that_is_not_planned_status_is_flagged
    error = rejection(ids: %w[c1], coverage: [planned("c1").merge("status" => "covered")])
    assert_equal "repro clause c1 #{SUFFIX}", error.message
  end

  private

  def planned(id, node: "VERIFY")
    {"outcome_id" => id, "status" => "planned", "planned_node" => node}
  end

  def rejection(ids:, coverage:)
    assert_raises(Rejected) { validate(ids: ids, coverage: coverage) }
  end

  def validate(ids:, coverage:)
    report = {"status" => "reproduced", "clause_ids" => ids}
    plan = {"steps" => [{"evidence" => [{"kind" => "reproduction", "ref" => "repro_report"}]}]}
    PrGraph::Contracts::ReproPlan.new(checks: FakeChecks.new)
      .validate!(report, implementation_plan: plan, test_plan: {"coverage" => coverage})
  end
end
