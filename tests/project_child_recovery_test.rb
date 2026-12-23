# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/project_presets_helpers"

class ProjectChildRecoveryTest < Minitest::Test
  include ProjectPresetsHelpers

  def test_failed_stack_handoff_is_visible_immediately_and_retry_reuses_the_child
    project, child = failed_stack
    out = tick(project)
    assert_equal ["stack issue launch failed: unavailable"], out.dig("waiting_on", "ISS-2")
    assert_empty out["launched"]
    assert_retry(project, child: child)
  end

  def test_a_late_writer_clears_only_the_recovered_launch_error
    project, child = failed_stack
    project.update(child_launch_errors: project.state["child_launch_errors"].merge("unrelated" => "keep"))
    child.update(status: "running")
    assert_equal ["stack issue is running"], tick(project).dig("waiting_on", "ISS-2")
    assert_equal [{"unrelated" => "keep"}, "started"], launch_state(project, node: "ISS-2")
  end

  def test_delivery_after_a_failed_handoff_advances_the_stack_once
    project, child = failed_stack
    assert_advances(project, child: child)
    assert_equal [{}, "started"], launch_state(project, node: "ISS-2")
  end

  def test_stack_reports_exact_stopped_status_then_advances_on_delivery
    project = start_project("giraffe-project-stack").last
    child = child_run(spawned.first.last)
    assert_stopped(project, child: child, node: "ISS-1", subject: "stack issue")
    assert_advances(project, child: child, node: "ISS-2")
  end

  def test_prototype_waits_on_the_actual_status_then_finishes_on_delivery
    project = start_project("giraffe-project-prototype").last
    child = child_run(spawned.first.last)
    assert_stopped(project, child: child, node: "project", subject: "project pull request")
    assert_finished(project, child: child)
  end

  def test_a_paused_prototype_handoff_keeps_its_error_until_recovery
    project = start_project("giraffe-project-prototype").last
    child = child_run(spawned.first.last)
    mark_paused_handoff(project, child: child)
    assert_equal ["project pull request is paused (launch failed: unavailable)"], tick(project).dig("waiting_on", "project")
    assert_finished(project, child: child)
  end

  private

  def tick(project, launcher: spawner) = Giraffe::Project::Driver.new(project.reload!, launcher: launcher).tick

  def failed_stack
    project = start_project("giraffe-project-stack").last
    deliver_branch!(child_run(spawned.first.last))
    out = tick(project, launcher: ->(*) { raise Giraffe::Error, "unavailable" })
    assert_equal ["stack issue launch failed: unavailable"], out.dig("waiting_on", "ISS-2")
    [project, child_run(out.fetch("launched").first.fetch("child_run_id"))]
  end

  def launch_state(project, node:)
    state = project.reload!.state
    [state["child_launch_errors"], state.dig("child_launches", node)]
  end

  def assert_retry(project, child:)
    project.update(child_launches: project.state["child_launches"].merge("ISS-2" => "intent"))
    assert_equal [child.id, true], tick(project).fetch("launched").first.values_at("child_run_id", "launched")
    assert_equal [{}, "started"], launch_state(project, node: "ISS-2")
    assert_equal [child.id], spawned.drop(1).map(&:last)
    assert_empty tick(project)["launched"]
  end

  def assert_advances(project, child:, node: "ISS-3")
    head = deliver_branch!(child)
    assert_equal [node], tick(project)["decisions"].map { |decision| decision["issue"] }
    assert_equal [node, project.id, head, "giraffe/#{child.id}"], spawned.last.first(4)
    assert_empty tick(project)["launched"]
  end

  def assert_stopped(project, child:, node:, subject:)
    %w[paused failed cancelled].each do |status|
      child.update(status: status)
      out = tick(project)
      assert_equal [["#{subject} is #{status}"], [], []], [out.dig("waiting_on", node), out["decisions"], out["launched"]]
    end
  end

  def mark_paused_handoff(project, child:)
    child.update(status: "paused")
    project.update(child_launches: {"project" => "failed"}, child_launch_errors: {"project" => "unavailable"})
  end

  def assert_finished(project, child:)
    child.update(status: "delivered")
    assert_equal({}, tick(project)["waiting_on"])
    assert_equal [{}, "started"], launch_state(project, node: "project")
    assert_equal ["delivered", 1], [project.state["status"], spawned.size]
  end
end
