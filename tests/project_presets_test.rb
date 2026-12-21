# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/project_presets_helpers"
require_relative "../lib/giraffe/cli_status"

# Verifies Project Prototype and Project Stack presets, inheritance, StackPrBase, and RunSummary/CliStatus.
class ProjectPresetsTest < Minitest::Test
  include ProjectPresetsHelpers

  def test_project_prototype_launches_one_issue_run_for_all_tickets_and_finishes_after_delivery
    _config, project = start_project("giraffe-project-prototype")
    child = assert_prototype_launch(project)
    assert_empty Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick["launched"]
    child.update(status: "delivered")
    assert_equal [[], "delivered"], [Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick["launched"], project.reload!.state["status"]]
  end

  def test_project_prototype_reports_a_failed_launch_with_and_without_an_error
    _config, project = start_project("giraffe-project-prototype")
    [["boom", "project pull request launch failed: boom"], [nil, "project pull request launch failed"], ["", "project pull request launch failed"]].each do |error, expected|
      project.update(child_launches: {"project" => "failed"}, child_launch_errors: error ? {"project" => error} : {})
      assert_equal [expected], Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick.dig("waiting_on", "project")
    end
  end

  def test_project_stack_launches_one_pr_per_ticket_in_dependency_order_on_the_previous_branch
    config, project = start_project("giraffe-project-stack")
    first_sha = assert_stack_first(project)
    second_id = assert_stack_second(config, project: project, first_sha: first_sha)
    assert_stack_finish(project, second_id: second_id)
  end

  def test_project_stack_reports_a_failed_launch_with_and_without_an_error
    _config, project = start_project("giraffe-project-stack")
    Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick
    [["boom", "stack issue launch failed: boom"], [nil, "stack issue launch failed"], ["", "stack issue launch failed"]].each do |error, expected|
      assert_equal [expected], stack_failed_wait(project, error: error)
    end
  end

  def test_project_stack_keeps_the_status_wording_for_a_child_that_did_not_fail_to_launch
    _config, project = start_project("giraffe-project-stack")
    Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick
    assert_match(/\Astack issue is /, stack_wait(project, launches: {}).first)
  end

  def test_project_preset_inheritance_pins_mode_and_forbids_switching_mode_or_short_finish
    lib = Giraffe::Workflows::Library.new(Giraffe::Config.new(base))
    child = {"id" => "team-stack", "name" => "Team Stack", "scope" => "project", "parent" => "giraffe-project-stack", "version" => 0, "finish" => "DONE", "nodes" => [], "settings" => {}}
    assert_equal "stack", lib.validate(child)["project_mode"]
    assert_raises(Giraffe::Workflows::Invalid) { lib.validate(child.merge("project_mode" => "prototype")) }
    assert_raises(Giraffe::Workflows::Invalid) { lib.validate(child.merge("finish" => "PUBLISH")) }
  end

  def test_run_summary_and_cli_status_report_completion_for_finished_runs
    _config, project = start_project("giraffe-project-prototype")
    child = child_run(spawned.first.last)
    child.update(status: "delivered")
    payload = Giraffe::CliStatus.for(child.reload!, graph: Giraffe::GraphView.new(child).snapshot, command: "status")
    assert_equal [true, "delivered", child.path], payload["completion"].values_at("complete", "status", "run_jsonl")
  end

  def test_graph_rollup_hides_milestones_in_prototype_mode_and_lists_issues_in_stack_mode
    _config, proto = start_project("giraffe-project-prototype")
    assert_empty Giraffe::GraphRollup::Pinned.new(loader: ->(_, _) { nil }).unstarted(proto.reload!)
    _config2, stack = start_project("giraffe-project-stack")
    unstarted = Giraffe::GraphRollup::Pinned.new(loader: ->(_, _) { nil }).unstarted(stack.reload!).map { |row| row["node"] }
    assert_equal %w[ISS-2 ISS-3], unstarted.sort
  end

  private

  def stack_failed_wait(project, error:)
    stack_wait(project, launches: {"ISS-1" => "failed"}, errors: error ? {"ISS-1" => error} : {}).tap do |wait|
      refute_includes wait.join, "not started"
    end
  end

  def stack_wait(project, launches:, errors: {})
    project.update(child_launches: launches, child_launch_errors: errors)
    Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick.dig("waiting_on", "ISS-1")
  end

  def assert_prototype_launch(project)
    assert_equal [1, "proj-1", project.id], [spawned.size, spawned.first[0], spawned.first[1]]
    child = child_run(spawned.first.last)
    assert_equal ["issue", %w[giraffe-project-prototype DONE]], [child.state["kind"], child.config["workflow_snapshot"].values_at("id", "finish")]
    %w[ISS-1 ISS-2 ISS-3].each { |id| assert_includes child.state.dig("ticket", "description"), id }
    child
  end

  def assert_stack_first(project)
    assert_equal ["ISS-1", project.id, sha, "main"], spawned.first.first(4)
    assert_empty Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick["launched"]
    deliver_branch!(child_run(spawned.first.last))
  end

  def assert_stack_second(config, project:, first_sha:)
    Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick
    second = spawned.last
    assert_equal ["ISS-2", project.id, first_sha, "giraffe/#{spawned.first.last}"], second.first(4)
    assert_includes Giraffe::Control.new(config).call("action" => "observe", "id" => second.last).dig("run", "actions"), "cancel"
    second.last
  end

  def assert_stack_finish(project, second_id:)
    deliver_branch!(child_run(second_id))
    Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick
    assert_equal "ISS-3", spawned.last.first
    deliver_branch!(child_run(spawned.last.last))
    assert_equal "delivered", Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick.then { project.reload!.state["status"] }
  end
end
