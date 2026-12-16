# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/project_scenario_helpers"

# End-to-end scenario over a stubbed Linear project, driven by scheduler ticks against fake child runs.
class ProjectScenarioTest < Minitest::Test
  LIMITS = ProjectScenarioWorld::LIMITS

  def setup = (@world = ProjectScenarioWorld.new)
  def teardown = world.cleanup

  def test_two_milestones_with_cross_dependency_and_parked_child_survive_restart
    assert world.preview["schedulable"]
    advance_through_ticks
    assert_final_waiting_and_caps
    assert_restart_preserves_hierarchy
  end

  def test_restart_mid_run_does_not_duplicate_running_children
    assert_equal %w[GIR-1 GIR-2], started(world.tick)
    snapshot = world.hierarchy
    world.spawned.clear
    assert_equal [[], [], snapshot, [[1, 2]]], [started(world.tick), world.spawned, world.hierarchy, world.samples.last(1)]
  end

  private

  attr_reader :world

  def started(result) = result["decisions"].select { |d| d["action"] == "start_issue" }.map { |d| d["issue"] }.sort

  def advance_through_ticks
    assert_first_tick(world.tick)
    world.finish("GIR-1", "verified", "draft_pr", state: "running")
    world.finish("GIR-2", "parked", state: "parked")
    assert_second_tick(world.tick)
    assert_third_and_merge_ticks
  end

  def assert_first_tick(first)
    assert_equal %w[GIR-1 GIR-2], started(first)
    assert_match(/GIR-1 is not started \(requires merged\)/, first["waiting_on"]["GIR-4"].first)
    assert_match(/GIR-2 is not started/, first["waiting_on"]["GIR-5"].first)
    assert_match(/max_active_issues/, first["waiting_on"]["GIR-3"].first)
    assert_match(/max_active_issues/, first["waiting_on"]["GIR-6"].first)
  end

  def assert_second_tick(second)
    assert_equal %w[GIR-3], started(second)
    assert_match(/GIR-1 is running \(requires merged\)/, second["waiting_on"]["GIR-4"].first)
    assert_match(/GIR-2 is parked/, second["waiting_on"]["GIR-5"].first)
  end

  def assert_third_and_merge_ticks
    world.finish("GIR-3", "merged")
    assert_second_milestone_starts(world.tick)
    world.finish("GIR-6", "merged")
    assert_equal [[], true], [started(world.decide), world.decide["waiting_on"].key?("GIR-4")]
    complete_merged_dependency
  end

  def assert_second_milestone_starts(third_a)
    assert_equal %w[GIR-6], started(third_a)
    assert_equal %w[start_milestone start_issue], third_a["decisions"].map { |d| d["action"] }
    assert_match(/GIR-1 is running \(requires merged\)/, third_a["waiting_on"]["GIR-4"].first)
  end

  def complete_merged_dependency
    world.finish("GIR-1", "merged")
    assert_equal %w[GIR-4], started(world.tick)
    world.finish("GIR-4", "merged")
  end

  def assert_final_waiting_and_caps
    final = world.tick
    assert_equal [[], ["GIR-5"]], [final["decisions"], final["waiting_on"].keys]
    assert_match(/GIR-2 is parked/, final["waiting_on"]["GIR-5"].first)
    assert_equal ["parked", false], [world.issue_record("GIR-2")["state"], world.issue_record("GIR-2")["outcomes"].include?("merged")]
    assert_caps_and_launched_issues
  end

  def assert_caps_and_launched_issues
    assert world.samples.all? { |m, i| m <= LIMITS["max_active_milestones"] && i <= LIMITS["max_active_issues"] }, world.samples.inspect
    assert_equal %w[GIR-1 GIR-2 GIR-3 GIR-4 GIR-6], world.issues_launched
  end

  def assert_restart_preserves_hierarchy
    before, spawned_before, dirs_before = world.hierarchy, world.spawned.dup, world.run_dirs
    world.spawned.clear
    assert_after_restart_tick(before)
    assert_equal [[], dirs_before, before], [world.spawned, world.run_dirs, world.hierarchy]
    assert_equal [8, 7, spawned_before.uniq], [dirs_before.size, spawned_before.size, spawned_before]
  end

  def assert_after_restart_tick(before)
    assert_equal before, world.hierarchy
    after_tick = world.tick
    assert_equal [[], ["GIR-5"]], [after_tick["decisions"], after_tick["waiting_on"].keys]
    3.times { world.records; world.hierarchy }
  end
end
