# frozen_string_literal: true

require_relative "support/harness_fixture"
require_relative "support/review_thread_transport"

# One finding goes from its review thread through BUILD to a fixed, answered and resolved thread. A wrong one is answered
# with the reason and stays open for the person who reviews the pull request.
class BotFeedbackRepairE2eTest < Minitest::Test
  include HarnessFixture

  FINDING = "🔴 **Normalize the greeting**"

  def test_an_open_thread_is_repaired_in_one_build_answered_once_and_resolved
    run = deliver(red_then_green_script.merge("bot_feedback" => [method(:judge)] * 2))
    assert_equal ["delivered", %w[finding fixed]], [run.state["status"], judged]
    assert_equal [["OPEN", "app.rb", 12, "bug", FINDING]], evidence.map { |row| row.values_at("thread_id", "path", "line", "severity", "body") }
    assert_equal [["OPEN", true]], transport.replies.map { |id, body| [id, body.include?("Addressed in #{live_head}.")] }
    assert transport.threads.first.resolved
  end

  def test_a_run_with_a_wrong_finding_is_delivered_with_the_reason_in_its_open_thread
    run = deliver(post_publication_script.merge("bot_feedback" => [{"questions" => [], "decision" => "declined", "reason" => "The ticket asks for this."}]))
    assert_equal ["delivered", nil, false], [run.state["status"], run.state.dig("runtime", "post_publication_feedback"), transport.threads.first.resolved]
    assert_equal [["OPEN", true]], transport.replies.map { |id, body| [id, body.start_with?("No change made. The ticket asks for this.")] }
  end

  private

  attr_reader :transport, :judged

  def setup_reviewer
    @judged, @github = [], PostGitHub.new
    @transport = ReviewThreadTransport.new { live_head if github.calls.any? }
    open_threads
  end

  def deliver(data)
    setup_reviewer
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
