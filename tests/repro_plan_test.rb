# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/pr_graph/contracts/repro_plan"

class ReproPlanTest < Minitest::Test
  class RaisingChecks
    def fail!(message)
      raise message
    end
  end

  PLAN = { "steps" => [{ "evidence" => [{ "kind" => "reproduction", "ref" => "repro_report" }] }] }.freeze
  SUFFIX = "must be planned for VERIFY so the repro is re-run against the candidate"

  def test_all_clauses_planned_for_verify_passes
    validate(%w[c1 c2], [item("c1", "VERIFY"), item("c2", "VERIFY")])
  end

  def test_single_missing_clause_uses_singular_message
    error = assert_raises(RuntimeError) { validate(%w[c1 c2], [item("c1", "VERIFY")]) }
    assert_equal "repro clause c2 #{SUFFIX}", error.message
  end

  def test_multiple_missing_clauses_are_listed_in_order
    error = assert_raises(RuntimeError) { validate(%w[c1 c2 c3], [item("c2", "IMPLEMENT"), item("c3", "VERIFY")]) }
    assert_equal "repro clauses c1, c2 #{SUFFIX}", error.message
  end

  def test_clause_planned_for_another_node_is_flagged
    error = assert_raises(RuntimeError) { validate(%w[c1], [item("c1", "IMPLEMENT")]) }
    assert_equal "repro clause c1 #{SUFFIX}", error.message
  end

  private

  def item(id, node)
    { "outcome_id" => id, "status" => "planned", "planned_node" => node }
  end

  def validate(ids, coverage)
    report = { "status" => "reproduced", "clause_ids" => ids }
    PrGraph::Contracts::ReproPlan.new(checks: RaisingChecks.new)
      .validate!(report, implementation_plan: PLAN, test_plan: { "coverage" => coverage })
  end
end
