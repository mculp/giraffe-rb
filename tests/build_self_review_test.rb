# frozen_string_literal: true

require_relative "support/harness_fixture"
require_relative "support/review_thread_transport"

# What BUILD's own reviewer is told about work it would otherwise misjudge.
class BuildSelfReviewContextTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  FINDING = "🔴 **Normalize the greeting**"
  KEY = "bot_feedback_repairs"

  def test_the_review_of_a_bot_repair_names_the_finding_it_repairs
    deliver(red_then_green_script)
    first, repair = inputs_of_calls_to("review")
    refute first.key?(KEY), "nothing is being repaired yet"
    assert_equal [["app.rb", 12, FINDING]], findings_in(repair)
    refute inputs_of_calls_to("build").last.key?(KEY), "the repairing batch has them as its assignment"
  end

  def test_a_review_fix_after_the_repair_is_told_to_keep_it
    data = red_then_green_script
    data["review"] = [data["review"][0], data["review"][0].merge("findings" => [blocking_finding]), data["review"][0]]
    data["build"] << edit("Adjust the greeting", content: "puts 'fixed'\n# ci fix\n# adjusted\n")
    deliver(data)
    assert_equal [[["app.rb", 12, FINDING]]] * 2, [inputs_of_calls_to("build"), inputs_of_calls_to("review")].map { |calls| findings_in(calls.last) }
  end

  def test_the_repair_stays_known_when_ci_then_sends_the_candidate_back
    deliver(twice_repaired_script, ci: %w[passed failed passed])
    assert_equal "CI-WATCH", inputs_of_calls_to("build").last.dig("post_publication_feedback", "node")
    assert_equal [[["app.rb", 12, FINDING]]] * 2, [inputs_of_calls_to("build"), inputs_of_calls_to("review")].map { |calls| findings_in(calls.last) }
  end

  def test_nothing_is_left_to_repair_once_bot_feedback_is_clean
    run = deliver(red_then_green_script)
    assert_equal ["delivered", []], [run.state["status"], run.state.dig("runtime", KEY)]
  end

  def test_the_reviewer_is_told_what_is_verified_after_build
    passing = [[RbConfig.ruby, "-e", "exit 0"]]
    execute(start(verify_checks: passing, build_sandbox: "strict"))
    assert_equal({"build_sandbox" => "strict", "verify_checks" => passing, "screen_checks" => [], "workflow_tools" => []},
                 inputs_of_calls_to("review").first["verified_after_build"])
  end

  def test_only_the_tools_this_workflow_runs_are_named
    context = Struct.new(:run, :runtime, :git, :worktree, :base_sha).new(
      Struct.new(:config).new({"workflow_tools" => {"Unused" => {}}, "workflow_snapshot" => {"nodes" => [{"kind" => "tool", "tool" => "Browser"}, {"kind" => "check", "check" => "Lint"}]}}),
      {}, git, repo, git.head(repo)
    )
    assert_equal ["Browser"], Giraffe::Steps::Build::ReviewInputs.new(context).for({}, checks: []).dig("verified_after_build", "workflow_tools")
  end

  def test_the_review_prompt_covers_both
    prompt = File.read(File.join(ROOT, "prompts/review.md"))
    ["`bot_feedback_repairs`", "Never ask for a repair to be reverted", "`verified_after_build`", "is never blocking"].each { |text| assert_includes prompt, text }
  end

  private

  attr_reader :transport

  def findings_in(inputs) = inputs.fetch(KEY).map { |row| row.values_at("path", "line", "body") }

  def twice_repaired_script
    data = red_then_green_script
    data["build"] << edit("Fix CI", content: "puts 'fixed'\n# ci fix\n# again\n")
    data["pr_body"] << data["pr_body"].last
    %w[review audit].each { |role| data[role] << data[role][0] }
    data
  end

  def deliver(data, ci: ["passed"])
    open_finding(ci)
    judged = data.merge("bot_feedback" => [method(:judge)] * 3)
    start(workflow: {"finish" => "DONE"}).tap { |run| execute(run, data: judged, feedback: PrGraph::GitHubFeedback.new(runner: transport)) }
  end

  def open_finding(ci)
    @github = PostGitHub.new.tap { |fake| fake.ci = ci }
    @transport = ReviewThreadTransport.new { live_head if github.calls.any? }
    transport.add_thread("OPEN", body: FINDING)
  end

  def judge(request)
    repaired = JSON.parse(request[:prompt].lines.last).dig("inputs", "repair_diff").to_s.include?("# ci fix")
    {"questions" => [], "decision" => repaired ? "fixed" : "finding", "reason" => "judged"}
  end

  def live_head = github.reconcile_pr(repo: "example/app", pr_number: 12).dig("pull_request", "head_sha")
end

# A fix that changes nothing cannot change the next review, so BUILD stops instead of paying for the rounds it has left.
class BuildZeroDiffStopTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  STOPPED = Giraffe::Steps::Build::RoundProgress::NO_CHANGE_REASON

  def test_one_fix_that_changes_nothing_ends_the_loop
    run = stopped_run([:block], builds: [no_edit] * 4)
    assert_equal [2, 1], [calls_to("build").length, calls_to("review").length]
    assert_equal "paused", run.state["status"]
    assert_build_progress(run, review: 1, fixes: 1, limit: 4)
  end

  def test_a_fix_that_changed_something_still_earns_the_next_round
    stopped_run(%i[block block], builds: [edit("Fix", content: "puts 'fixed' # one\n"), no_edit, no_edit])
    assert_equal [3, 2], [calls_to("build").length, calls_to("review").length]
  end

  def test_a_resume_gets_a_fresh_review_and_one_more_fix
    run = stopped_run(%i[block block pass], builds: [no_edit, edit("Fix", content: "puts 'fixed' # one\n")])
    execute(resumed = Giraffe::Run.load(run.path), data: runner)
    assert_equal ["draft_pr", 3, 3], [resumed.state["status"], calls_to("build").length, calls_to("review").length]
  end

  # The answer is new to the reviewer, so its next review is not a repeat even when the writer put its edit back.
  def test_an_answered_fix_that_ends_unchanged_is_reviewed_with_the_answer
    run = start(max_fix_rounds: 3).tap { |started| execute(started, data: answered_fix_script) }
    run.answer(run.state["questions"].first["id"], text: "Leave it, that finding is out of scope")
    execute(run, data: runner)
    assert_equal ["draft_pr", 2], [run.state["status"], calls_to("review").length]
    assert_includes calls_to("review").last[:prompt], "that finding is out of scope"
  end

  private

  def no_edit = {"output" => {"questions" => [], "summary" => "The sandbox blocks this check"}}

  def answered_fix_script
    data = limit_script(%i[block pass], fixes: 0)
    original = data["build"][0]["writes"].fetch("app.rb")
    data["build"] += [{"output" => {"questions" => ["Is this in scope?"]}, "writes" => {"app.rb" => "puts 'fixed' # maybe\n"}}, edit("Put it back", content: original)]
    data
  end

  def stopped_run(reviews, builds:)
    data = limit_script(reviews, fixes: 0)
    data["build"] += builds
    run = start(max_fix_rounds: 3)
    assert_equal STOPPED, assert_raises(Giraffe::Error) { execute(run, data: data) }.message
    run
  end

  def assert_build_progress(run, review:, fixes:, limit:)
    build = read_run(run.config["runs_dir"], id: run.id).fetch("nodes").find { |node| node["id"] == "BUILD" }
    assert_equal({"review" => review, "review_limit" => limit, "fixes" => fixes}, build["build_round"])
    assert_equal [STOPPED, {"reason" => "fix_round_limit", "worktree" => build_worktree(run)}], build.values_at("reason", "build_recovery")
  end
end
