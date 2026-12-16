# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/project/preview"
require_relative "../lib/giraffe/project/scheduler"

module ProjectSchedulerHelpers
  S = Giraffe::Project::Scheduler

  private

  def project(issues, blockers: [], milestones: nil)
    list = milestones || [{"id" => "m1", "issue_ids" => issues}]
    Giraffe::Project::Preview.build("milestones" => list, "issues" => issues.map { |id| {"id" => id} }, "blockers" => blockers)
  end

  def run_rec(state, outcomes: [], id: "run") = {"run_id" => id, "state" => state, "outcomes" => outcomes}
  def starts(result) = result["decisions"].select { |d| d["action"] == "start_issue" }.map { |d| d["issue"] }
end

# Dependency outcomes, non-running blockers, and refusal checks in Project::Scheduler.
class ProjectSchedulerDependencyTest < Minitest::Test
  include ProjectSchedulerHelpers

  OUTCOMES = %w[verified draft_pr delivered merged approved].freeze

  def test_default_required_outcome_is_merged
    preview = project(%w[A B], blockers: [{"blocker" => "A", "blocked" => "B"}])
    result = S.decide(preview: preview, records: {"issues" => {"A" => run_rec("complete", outcomes: %w[verified draft_pr])}})
    assert_empty starts(result)
    assert_match(/requires merged/, result["waiting_on"]["B"].first)
    assert_equal ["B"], starts(S.decide(preview: preview, records: {"issues" => {"A" => run_rec("complete", outcomes: %w[merged])}}))
  end

  OUTCOMES.each do |outcome|
    define_method("test_edge_requiring_#{outcome}_waits_until_recorded") do
      preview = project(%w[A B], blockers: [{"blocker" => "A", "blocked" => "B", "required" => outcome}])
      assert_empty starts(S.decide(preview: preview, records: {"issues" => {"A" => run_rec("complete", outcomes: OUTCOMES - [outcome])}}))
      assert_equal ["B"], starts(S.decide(preview: preview, records: {"issues" => {"A" => run_rec("complete", outcomes: [outcome])}}))
    end
  end

  def test_published_draft_never_satisfies_delivered_or_merged
    records = {"issues" => {"A" => run_rec("running", outcomes: %w[draft_pr])}}
    %w[delivered merged].each do |required|
      assert_empty starts(S.decide(preview: project(%w[A B], blockers: [{"blocker" => "A", "blocked" => "B", "required" => required}]), records: records))
    end
    assert_equal ["B"], starts(S.decide(preview: project(%w[A B], blockers: [{"blocker" => "A", "blocked" => "B", "required" => "draft_pr"}]), records: records))
  end

  def test_parked_failed_and_lost_block_only_dependents
    %w[parked failed lost].each { |state| assert_non_running_blocker(state) }
  end

  def test_unstarted_blocker_is_not_complete
    result = S.decide(preview: project(%w[A B], blockers: [{"blocker" => "A", "blocked" => "B"}]), limits: {"max_active_issues" => 1})
    assert_equal ["A"], starts(result)
    assert_match(/A is not started/, result["waiting_on"]["B"].first)
  end

  def test_refuses_when_preview_has_missing_links
    result = S.decide(preview: project(%w[A], blockers: [{"blocker" => "OUT", "blocked" => "A"}]))
    assert_empty result["decisions"]
    assert_match(/OUT is outside the project/, result["refused"])
  end

  def test_refuses_when_preview_has_cycles
    result = S.decide(preview: project(%w[A B], blockers: [{"blocker" => "A", "blocked" => "B"}, {"blocker" => "B", "blocked" => "A"}]))
    assert_empty result["decisions"]
    assert_match(/cycles/, result["refused"])
  end

  def test_refuses_unknown_required_outcome
    preview = project(%w[A B], blockers: [{"blocker" => "A", "blocked" => "B", "required" => "shipped"}])
    assert_match(/unknown required outcome: shipped/, S.decide(preview: preview)["refused"])
  end

  private

  def assert_non_running_blocker(state)
    preview = project(%w[A B C], blockers: [{"blocker" => "A", "blocked" => "B"}])
    result = S.decide(preview: preview, records: {"issues" => {"A" => run_rec(state)}})
    assert_equal ["C"], starts(result), state
    assert_match(/A is #{state}/, result["waiting_on"]["B"].first)
  end
end

# Concurrency caps, milestone ordering, idempotency, and cross-milestone dependencies.
class ProjectSchedulerCapacityTest < Minitest::Test
  include ProjectSchedulerHelpers

  def test_global_issue_cap_defaults_to_two_and_counts_only_running
    preview = project(%w[A B C D])
    result = S.decide(preview: preview)
    assert_equal [%w[A B], %w[max_active_issues]], [starts(result), result["waiting_on"]["C"].map { |r| r[/max_active_issues/] }]
    records = {"milestones" => {"m1" => run_rec("running")}, "issues" => {"A" => run_rec("running"), "B" => run_rec("parked"), "C" => run_rec("complete")}}
    assert_equal %w[D], starts(S.decide(preview: preview, records: records))
  end

  def test_running_issues_never_exceed_cap
    records = {"milestones" => {"m1" => run_rec("running")}, "issues" => {"A" => run_rec("running"), "B" => run_rec("running")}}
    assert_empty starts(S.decide(preview: project(%w[A B C]), records: records))
  end

  def test_per_milestone_cap_bounded_by_global
    preview = project(%w[A B C D], milestones: [{"id" => "m1", "issue_ids" => %w[A B]}, {"id" => "m2", "issue_ids" => %w[C D]}])
    assert_equal %w[A C], starts(S.decide(preview: preview, limits: {"max_active_issues" => 3, "max_active_issues_per_milestone" => 1}))
    assert_equal %w[A], starts(S.decide(preview: preview, limits: {"max_active_issues" => 1, "max_active_issues_per_milestone" => 5}))
  end

  def test_milestone_cap_limits_started_milestones
    preview = project(%w[A B C], milestones: [{"id" => "m1", "issue_ids" => %w[A]}, {"id" => "m2", "issue_ids" => %w[B]}, {"id" => "m3", "issue_ids" => %w[C]}])
    result = S.decide(preview: preview, limits: {"max_active_milestones" => 2, "max_active_issues" => 5})
    assert_equal %w[m1 m2], result["decisions"].select { |d| d["action"] == "start_milestone" }.map { |d| d["milestone"] }
    assert_equal %w[A B], starts(result)
    assert_match(/max_active_milestones/, result["waiting_on"]["C"].first)
  end

  def test_milestone_start_precedes_its_first_issue
    result = S.decide(preview: project(%w[A]))
    assert_equal [{"action" => "start_milestone", "milestone" => "m1"}, {"action" => "start_issue", "issue" => "A", "milestone" => "m1"}], result["decisions"]
  end

  def test_started_issues_are_never_started_again
    records = {"milestones" => {"m1" => run_rec("running")}, "issues" => {"A" => run_rec("lost")}}
    assert_empty S.decide(preview: project(%w[A]), records: records)["decisions"]
  end

  def test_cross_milestone_dependency_waits_only_dependents
    preview = project(%w[A B C D], blockers: [{"blocker" => "A", "blocked" => "C", "required" => "approved"}],
                                   milestones: [{"id" => "m1", "issue_ids" => %w[A B]}, {"id" => "m2", "issue_ids" => %w[C D]}])
    result = S.decide(preview: preview, limits: {"max_active_issues" => 5})
    assert_equal %w[A B D], starts(result)
    assert_match(/A is not started/, result["waiting_on"]["C"].first)
  end
end
