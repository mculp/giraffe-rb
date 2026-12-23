# frozen_string_literal: true

require_relative "support/harness_fixture"
require_relative "support/review_thread_transport"

# One finding goes from its review thread through BUILD to a fixed, answered thread.
class BotFeedbackRepairE2eTest < Minitest::Test
  include HarnessFixture

  FINDING = "🔴 **Normalize the greeting**"

  def test_an_open_thread_is_repaired_in_one_build_and_answered_once
    run = deliver
    assert_equal ["delivered", %w[finding fixed]], [run.state["status"], judged]
    assert_equal [["OPEN", "app.rb", 12, "bug", FINDING]], evidence.map { |row| row.values_at("thread_id", "path", "line", "severity", "body") }
    assert_equal [["OPEN", true]], transport.replies.map { |id, body| [id, body.include?("Addressed in #{live_head}.")] }
  end

  private

  attr_reader :transport, :judged

  def setup_reviewer
    @judged, @github = [], PostGitHub.new
    @transport = ReviewThreadTransport.new { live_head if github.calls.any? }
    open_threads
  end

  def deliver
    setup_reviewer
    data = red_then_green_script.merge("bot_feedback" => [method(:judge)] * 2)
    start(workflow: {"finish" => "DONE"}).tap { |run| execute(run, data: data, feedback: PrGraph::GitHubFeedback.new(runner: transport)) }
  end

  # The reviewer reads the first head only. Its open comment still applies to the next one.
  def open_threads
    transport.add_thread("OPEN", body: FINDING)
    transport.add_thread("RESOLVED", body: "🔴 Already handled", resolved: true)
    transport.add_thread("OUTDATED", body: "🔴 Code is gone", outdated: true)
  end

  def judge(request)
    inputs = JSON.parse(request[:prompt].lines.last).fetch("inputs")
    decision = inputs["repair_diff"].to_s.include?("# ci fix") ? "fixed" : "finding"
    judged << decision
    {"questions" => [], "decision" => decision, "reason" => "judged"}
  end

  def live_head = github.reconcile_pr(repo: "example/app", pr_number: 12).dig("pull_request", "head_sha")
  def evidence = inputs_of_calls_to("build").last.dig("post_publication_feedback", "evidence")
end
