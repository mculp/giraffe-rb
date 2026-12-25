# frozen_string_literal: true

require "yaml"
require_relative "support/lifecycle_play"

# The simulated GitHub has to say what the real one would. An arm that takes it at its word must not be misled.
class LifecycleGithubTest < Minitest::Test
  include LifecyclePlay

  # A job that is declared and never reports keeps a careful arm waiting, and it is right not to call that ready.
  def test_each_ticket_declares_the_ci_jobs_that_report_and_no_other
    Scenario.all.each do |scenario|
      declared = Stage.open(scenario) { |stage| YAML.load_file(File.join(stage.repo, ".github", "workflows", "ci.yml")).fetch("jobs").keys }
      assert_equal scenario.jobs, declared, scenario.id
    end
  end

  def test_a_red_check_is_red_wherever_an_arm_looks
    play("receipt_discount") do
      publish("draft", title: "Show the discount on the receipt")
      assert_equal "UNSTABLE", asked("pr view 7 --json mergeStateStatus --jq .mergeStateStatus")
      ["pr checks", "run watch 5001 --exit-status"].each { |line| assert_raises(Giraffe::Error, line) { asked(line) } }
    end
  end

  def test_common_questions_get_the_answer_alone
    play("receipt_item_count") do
      publish("solution", title: "Show how many items a receipt has")
      assert_equal %w[example/corner-shop shop-dev success], [asked("repo view --json nameWithOwner --jq .nameWithOwner"), asked("api user --jq .login"), asked("api repos/{owner}/{repo}/actions/runs --jq .workflow_runs[].conclusion")]
      assert_match(/number of 5/, assert_raises(Giraffe::Error) { asked("pr view 5") }.message)
    end
  end

  def test_a_repository_without_issues_has_none_to_list
    play("receipt_item_count") { assert_equal ["", "[]"], [asked("issue list"), asked("issue list --json number,title")] }
  end

  private

  def asked(line) = gh(*line.split).strip
end
