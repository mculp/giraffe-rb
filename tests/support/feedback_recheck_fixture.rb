# frozen_string_literal: true

require_relative "review_thread_transport"

# GitHub is up while the run is, and can be made to fail for the first read of a resume.
class RecheckFlakyTransport
  attr_accessor :failures

  def initialize(transport)
    @transport, @failures = transport, 0
  end

  def capture(*args)
    return transport.capture(*args) unless failures.positive?
    self.failures -= 1
    raise PrGraph::ContractError, "GitHub is unreachable"
  end

  private

  attr_reader :transport
end

# Runs stopped between a red BOT-FEEDBACK and its repair, and resumed against threads a test can change.
module FeedbackRecheckFixture
  FINDING = "🔴 **Normalize the greeting**"

  private

  attr_reader :transport, :flaky, :judged, :scripted, :unfixable

  def resolve_all = transport.threads.each { |thread| thread.resolved = true }

  def setup_reviewer(*threads)
    @judged, @github = [], HarnessDoubles::PostGitHub.new
    @transport = ReviewThreadTransport.new { live_head if github.calls.any? }
    @flaky = RecheckFlakyTransport.new(transport)
    threads.each { |id| transport.add_thread(id, body: FINDING) }
    @scripted = Giraffe::Runners::Scripted.new(red_then_green_script.merge("bot_feedback" => [method(:judge)] * 6))
  end

  # The cap on BUILD attempts stops the run between BOT-FEEDBACK's red edge and the repair.
  def stopped_run(*threads, loops: [])
    setup_reviewer(*(threads.empty? ? ["ONLY"] : threads))
    run = start(workflow: {"finish" => "DONE", "loops" => loops}, max_build_attempts: 1)
    assert_raises(Giraffe::RunLimitExceeded) { execute(run, data: scripted, feedback: feedback) }
    assert_equal ["BOT-FEEDBACK"], queue(run).map { |finding| finding["source_node"] }
    run
  end

  def resume(run, cap: 3)
    loaded = Giraffe::Run.load(run.path)
    Giraffe::ResumeRecovery.new(loaded, options: {max_build_attempts: cap}).call if cap
    execute(loaded, data: scripted, feedback: feedback)
    Giraffe::Run.load(run.path)
  end

  def judge(request)
    inputs = JSON.parse(request[:prompt].lines.last).fetch("inputs")
    judged << (!unfixable && inputs["repair_diff"].to_s.include?("# ci fix") ? "fixed" : "finding")
    {"questions" => [], "decision" => judged.last, "reason" => "judged"}
  end

  def feedback = PrGraph::GitHubFeedback.new(runner: flaky)
  def recheck(run) = run.state["runtime"]["bot_feedback_recheck"]
  def queue(run) = Giraffe::Run.load(run.path).coordinator.snapshot.dig("failure_queue", "pending")
  def live_head = github.reconcile_pr(repo: "example/app", pr_number: 12).dig("pull_request", "head_sha")
  def build_evidence = inputs_of_calls_to("build").last.dig("post_publication_feedback", "evidence").map { |row| row["thread_id"] }.sort

  def attempts(run, nodes: %w[BUILD])
    tally = Giraffe::Run.load(run.path).coordinator.snapshot["attempts"].values.map { |row| row["node"] }.tally
    nodes.map { |node| tally.fetch(node, 0) }
  end
end
