# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/project/preview"
require_relative "../lib/giraffe/project/scheduler"

class ProjectSchedulerTest < Minitest::Test
  S = Giraffe::Project::Scheduler

  def project(issues, blockers = [], milestones: nil)
    milestones ||= [{"id" => "m1", "issue_ids" => issues}]
    Giraffe::Project::Preview.build(
      "milestones" => milestones,
      "issues" => issues.map { |i| {"id" => i} },
      "blockers" => blockers
    )
  end

  def run_rec(state, outcomes = [], id: "run") = {"run_id" => id, "state" => state, "outcomes" => outcomes}

  def starts(result) = result["decisions"].select { |d| d["action"] == "start_issue" }.map { |d| d["issue"] }

  def test_default_required_outcome_is_merged
    preview = project(%w[A B], [{"blocker" => "A", "blocked" => "B"}])
    done = {"issues" => {"A" => run_rec("complete", %w[verified draft_pr])}}
    result = S.decide(preview: preview, records: done)
    assert_empty starts(result)
    assert_match(/requires merged/, result["waiting_on"]["B"].first)
    merged = {"issues" => {"A" => run_rec("complete", %w[merged])}}
    assert_equal ["B"], starts(S.decide(preview: preview, records: merged))
  end

  %w[verified draft_pr delivered merged approved].each do |outcome|
    define_method("test_edge_requiring_#{outcome}_waits_until_recorded") do
      preview = project(%w[A B], [{"blocker" => "A", "blocked" => "B", "required" => outcome}])
      others = (%w[verified draft_pr delivered merged approved] - [outcome])
      without = {"issues" => {"A" => run_rec("complete", others)}}
      assert_empty starts(S.decide(preview: preview, records: without))
      with = {"issues" => {"A" => run_rec("complete", [outcome])}}
      assert_equal ["B"], starts(S.decide(preview: preview, records: with))
    end
  end

  def test_published_draft_never_satisfies_delivered_or_merged
    %w[delivered merged].each do |required|
      preview = project(%w[A B], [{"blocker" => "A", "blocked" => "B", "required" => required}])
      records = {"issues" => {"A" => run_rec("running", %w[draft_pr])}}
      assert_empty starts(S.decide(preview: preview, records: records))
    end
    preview = project(%w[A B], [{"blocker" => "A", "blocked" => "B", "required" => "draft_pr"}])
    records = {"issues" => {"A" => run_rec("running", %w[draft_pr])}}
    assert_equal ["B"], starts(S.decide(preview: preview, records: records))
  end

  def test_parked_failed_and_lost_block_only_dependents
    %w[parked failed lost].each do |state|
      preview = project(%w[A B C], [{"blocker" => "A", "blocked" => "B"}])
      records = {"issues" => {"A" => run_rec(state)}}
      result = S.decide(preview: preview, records: records)
      assert_equal ["C"], starts(result), state
      assert_match(/A is #{state}/, result["waiting_on"]["B"].first)
    end
  end

  def test_unstarted_blocker_is_not_complete
    preview = project(%w[A B], [{"blocker" => "A", "blocked" => "B"}])
    result = S.decide(preview: preview, limits: {"max_active_issues" => 1})
    assert_equal ["A"], starts(result)
    assert_match(/A is not started/, result["waiting_on"]["B"].first)
  end

  def test_refuses_when_preview_has_missing_links
    preview = project(%w[A], [{"blocker" => "OUT", "blocked" => "A"}])
    result = S.decide(preview: preview)
    assert_empty result["decisions"]
    assert_match(/OUT is outside the project/, result["refused"])
  end

  def test_refuses_when_preview_has_cycles
    preview = project(%w[A B], [{"blocker" => "A", "blocked" => "B"}, {"blocker" => "B", "blocked" => "A"}])
    result = S.decide(preview: preview)
    assert_empty result["decisions"]
    assert_match(/cycles/, result["refused"])
  end

  def test_refuses_unknown_required_outcome
    preview = project(%w[A B], [{"blocker" => "A", "blocked" => "B", "required" => "shipped"}])
    assert_match(/unknown required outcome: shipped/, S.decide(preview: preview)["refused"])
  end

  def test_global_issue_cap_defaults_to_two_and_counts_only_running
    preview = project(%w[A B C D])
    result = S.decide(preview: preview)
    assert_equal %w[A B], starts(result)
    assert_equal %w[max_active_issues], result["waiting_on"]["C"].map { |r| r[/max_active_issues/] }
    # one running leaves one slot; parked and complete children do not count
    records = {"milestones" => {"m1" => run_rec("running")},
               "issues" => {"A" => run_rec("running"), "B" => run_rec("parked"), "C" => run_rec("complete")}}
    assert_equal %w[D], starts(S.decide(preview: preview, records: records))
  end

  def test_running_issues_never_exceed_cap
    preview = project(%w[A B C])
    records = {"milestones" => {"m1" => run_rec("running")},
               "issues" => {"A" => run_rec("running"), "B" => run_rec("running")}}
    assert_empty starts(S.decide(preview: preview, records: records))
  end

  def test_per_milestone_cap_bounded_by_global
    preview = project(%w[A B C D], milestones: [{"id" => "m1", "issue_ids" => %w[A B]}, {"id" => "m2", "issue_ids" => %w[C D]}])
    result = S.decide(preview: preview, limits: {"max_active_issues" => 3, "max_active_issues_per_milestone" => 1})
    assert_equal %w[A C], starts(result)
    over = S.decide(preview: preview, limits: {"max_active_issues" => 1, "max_active_issues_per_milestone" => 5})
    assert_equal %w[A], starts(over)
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
    preview = project(%w[A])
    records = {"milestones" => {"m1" => run_rec("running")}, "issues" => {"A" => run_rec("lost")}}
    assert_empty S.decide(preview: preview, records: records)["decisions"]
  end

  def test_cross_milestone_dependency_waits_only_dependents
    preview = project(%w[A B C D], [{"blocker" => "A", "blocked" => "C", "required" => "approved"}],
                      milestones: [{"id" => "m1", "issue_ids" => %w[A B]}, {"id" => "m2", "issue_ids" => %w[C D]}])
    result = S.decide(preview: preview, limits: {"max_active_issues" => 5})
    assert_equal %w[A B D], starts(result)
    assert_match(/A is not started/, result["waiting_on"]["C"].first)
  end
end
