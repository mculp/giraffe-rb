# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/project_driver_helpers"
require_relative "../lib/giraffe/project/runner"
require_relative "../lib/giraffe/cli_options"

# project_run keeps ticking while issue runs work, and stops when only a person can move the project on.
class ProjectRunnerTest < Minitest::Test
  include ProjectDriverFixtures

  def test_runs_every_issue_in_blocker_order_until_the_project_is_delivered
    result = run_project(start) { working.each { |child| settle(child, status: "delivered") } }
    assert_equal ["delivered", "delivered"], [result["status"], load_child(result["run_id"]).state["status"]]
    assert_equal %w[ISS-1 ISS-2 ISS-3 ISS-4], tickets.grep(/ISS/).sort
    assert_operator tickets.index("ISS-1"), :<, tickets.index("ISS-3")
    assert_equal %w[finished], result["issues"].map { |row| row["state"] }.uniq
  end

  def test_other_issues_carry_on_past_a_question_and_the_stop_names_it
    result = run_project(start) { ask_about_the_first_issue }
    asked = result["issues"].find { |row| row["issue"] == "ISS-1" }
    assert_equal ["stopped", "waiting for an answer", [{"id" => "q1", "text" => "Which format?"}]], asked.values_at("state", "reason", "questions")
    assert_equal ["stopped", ["ISS-1 is parked (requires delivered)"], true], [result["status"], result["waiting_on"]["ISS-3"], tickets.include?("ISS-4")]
    assert_equal ["ISS-1: waiting_for_answers | waiting for an answer"], lines.grep(/ISS-1: waiting/)
  end

  def test_an_issue_run_whose_process_died_stops_the_loop_instead_of_being_waited_on
    result = run_project(start) { working.each { |child| let_go(child) } }
    assert_equal "stopped", result["status"]
    assert_equal ["its process ended; resume the run"], result["issues"].map { |row| row["reason"] }.uniq
  end

  def test_running_it_again_after_the_answer_finishes_the_project
    project = start
    run_project(project) { ask_about_the_first_issue }
    parked = children.find { |child| child.state["status"] == "waiting_for_answers" }
    parked.update(status: "delivered", questions: [])
    assert_equal "delivered", run_project(project) { working.each { |child| settle(child, status: "delivered") } }["status"]
  end

  def test_a_cancelled_project_ends_the_loop
    project = start
    result = run_project(project) { load_child(project.id).cancel }
    assert_equal "cancelled", result["status"]
  end

  def test_a_cancellation_during_the_last_look_at_github_is_kept
    project = start(project: sample_project.merge("milestones" => [], "issues" => [sample_issues.first.except("milestone_id")], "blockers" => []))
    canceller = ->(_repo, _number) { load_child(project.id).cancel }
    result = run_project(project, pr_adapter: canceller) { working.each { |child| publish(child) } }
    assert_equal %w[cancelled cancelled], [result["status"], load_child(project.id).state["status"]]
  end

  def test_a_project_without_issues_stops_and_says_so
    result = run_project(start(project: sample_project.merge("milestones" => [], "issues" => [], "blockers" => []))) { nil }
    assert_equal ["stopped", {"proj-1" => ["the project has no issues"]}], result.values_at("status", "waiting_on")
  end

  def test_a_failed_launch_is_reported_with_its_error
    broken = ->(child, _revision, initial:) { raise Giraffe::Error, "no runner" if initial && child.state["kind"] == "issue" }
    project = start(launcher: broken)
    result = run_project(project, launcher: broken) { nil }
    assert_equal ["stopped", ["its run did not start: no runner"]], [result["status"], result["issues"].map { |row| row["reason"] }.uniq]
  end

  def test_interval_belongs_to_project_run_and_is_bounded
    assert_equal 5, Giraffe::CliOptions.new(%w[project_run run.jsonl --interval 5]).parse.options[:interval]
    [%w[status run.jsonl --interval 5], %w[project_run run.jsonl --interval 0]].each do |argv|
      assert_match(/--interval/, assert_raises(Giraffe::Error) { Giraffe::CliOptions.new(argv).parse }.message)
    end
  end

  private

  def writers = @writers ||= {}
  def lines = @lines ||= []

  # Stands in for the detached writer: the issue is running and its lock is held.
  def spawner
    ->(child, _revision, initial:) { occupy(child) if initial }
  end

  def occupy(child)
    spawned << child.id
    child.update(status: "running")
    hold(child) if child.state["kind"] == "issue"
  end

  def hold(child)
    lock = File.open(File.join(child.directory, "harness.lock"), File::RDWR | File::CREAT, 0o600)
    lock.flock(File::LOCK_EX)
    writers[child.id] = lock
  end

  def start(launcher: spawner, project: sample_project(blockers: [{"blocker" => "ISS-1", "blocked" => "ISS-3", "required" => "delivered"}]))
    review = Giraffe::Control::ProjectReview.new(config, input: {"action" => "review", "project" => project}, launcher: launcher).call
    load_child(Giraffe::Control::ProjectReview.new(config, input: start_input(project, review: review), launcher: launcher).call["run_id"])
  end

  UNMERGED = ->(_repo, _number) {}

  def run_project(project, launcher: spawner, pr_adapter: UNMERGED, &between)
    left = Array.new(10, between)
    pause = -> { left.empty? ? flunk("the project never settled") : left.pop.call }
    driver = Giraffe::Project::Driver.new(project, launcher: launcher, pr_adapter: pr_adapter)
    Giraffe::Project::Runner.new(project, driver: driver, pause: pause, report: ->(line) { lines << line }).call
  end

  def children = spawned.map { |id| load_child(id) }
  def tickets = children.map { |child| child.state.dig("ticket", "id") }
  def working = children.select { |child| child.state["status"] == "running" && child.state["kind"] == "issue" }

  def settle(child, **changes)
    child.update(**changes)
    let_go(child)
  end

  def publish(child)
    ProjectPublishManifestWriter.new(child, sha: "a" * 40, pr: 7).write
    settle(child, status: "delivered")
  end

  def ask_about_the_first_issue
    working.each { |child| child.state.dig("ticket", "id") == "ISS-1" ? ask(child) : settle(child, status: "delivered") }
  end

  def ask(child) = settle(child, status: "waiting_for_answers", questions: [{"id" => "q1", "text" => "Which format?"}])
  def let_go(child) = writers.delete(child.id)&.close
end
