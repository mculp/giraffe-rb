# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "../lib/giraffe/config"
require_relative "../lib/giraffe/steps/publish/recovery"
require_relative "../lib/giraffe/steps/bot_feedback"
require_relative "../lib/pr_graph/github/pr_ci"

class PostPublicationConfigReadinessTest < Minitest::Test
  def test_config_accepts_pr_draft_bot_reviewers_and_timeout
    Dir.mktmpdir do |dir|
      cfg = load_config(dir, extra: {"pr_draft" => false, "bot_reviewers" => ["devin-ai-integration[bot]"], "bot_review_timeout" => 420})
      assert_equal [false, ["devin-ai-integration[bot]"], 420], cfg.data.values_at("pr_draft", "bot_reviewers", "bot_review_timeout")
    end
  end

  def test_config_rejects_invalid_pr_draft_bot_reviewers_and_timeout
    invalid = [{"pr_draft" => "no"}, {"bot_reviewers" => [""]}, {"bot_reviewers" => "bot"}, {"bot_review_timeout" => 0}]
    Dir.mktmpdir do |dir|
      invalid.each { |extra| assert_raises(Giraffe::Error) { load_config(dir, extra: extra) } }
    end
  end

  def test_config_accepts_timeout_action_pause_continue_and_absent
    refute Giraffe::Config::DEFAULTS.key?("bot_review_timeout_action")
    ["pause", "continue", nil].each { |a| assert_equal a, timeout_action_config(a).data["bot_review_timeout_action"] }
  end

  def test_config_rejects_invalid_timeout_action
    ["skip", "", 1, true, ["pause"]].each do |a|
      assert_includes assert_raises(Giraffe::Error) { timeout_action_config(a) }.message, "bot_review_timeout_action"
    end
  end

  private

  def timeout_action_config(action)
    Dir.mktmpdir { |dir| load_config(dir, extra: {"bot_review_timeout_action" => action}) }
  end

  def load_config(dir, extra:)
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge("repo" => dir, "checks" => [["true"]], "spec_command" => ["true", "{spec}"]).merge(extra))
  end
end

class PublicationDraftModeTest < Minitest::Test
  SHA = "a" * 40

  class StubRunner
    attr_reader :commands

    def initialize(draft:)
      @draft, @commands = draft, []
    end

    def capture(*argv)
      commands << argv
      return SHA if argv.include?("rev-parse")
      return "https://github.com/acme/app/pull/7\n" if argv[0, 3] == %w[gh pr create]
      JSON.generate(api_response(argv))
    end

    private

    attr_reader :draft

    def api_response(argv)
      return {"node_id" => "R_1", "full_name" => "acme/app"} if argv.include?("repos/acme/app")
      return [] if argv.any? { |arg| arg.include?("/pulls?state=open") }
      {"node_id" => "PR_7", "number" => 7, "html_url" => "https://github.com/acme/app/pull/7", "draft" => draft,
       "state" => "open", "updated_at" => "2026-12-20T00:00:00Z", "base" => {"ref" => "main"},
       "head" => {"ref" => "feat/x", "sha" => SHA}}
    end
  end

  def test_publication_omits_draft_flag_when_draft_is_false_and_keeps_it_by_default
    assert_publish_mode(draft: false, expect_flag: false)
    assert_publish_mode(draft: true, expect_flag: true)
  end

  def test_publish_recovery_respects_expected_draft_flag
    github, saved = recovery_github(is_draft: false), ready_manifest(is_draft: false)
    assert_equal 7, Giraffe::Steps::Publish::Recovery.new(github: github, repo: "acme/app", expected_draft: false).confirm!(saved, candidate: SHA)
    assert_raises(Giraffe::Error) { Giraffe::Steps::Publish::Recovery.new(github: github, repo: "acme/app", expected_draft: true).confirm!(saved, candidate: SHA) }
  end

  private

  def recovery_github(is_draft:)
    live = ready_manifest(is_draft: is_draft)
    Object.new.tap { |gh| gh.define_singleton_method(:reconcile_pr) { |repo:, pr_number:| live } }
  end

  def assert_publish_mode(draft:, expect_flag:)
    Dir.mktmpdir do |dir|
      runner, manifest = run_publish(dir, draft: draft)
      create_cmd = runner.commands.find { |argv| argv[0, 3] == %w[gh pr create] }
      assert_equal [expect_flag, draft], [create_cmd.include?("--draft"), manifest.dig("pull_request", "is_draft")]
    end
  end

  def run_publish(dir, draft:)
    body = File.join(dir, "body.md").tap { |path| File.write(path, "Summary\n") }
    runner = StubRunner.new(draft: draft)
    [runner, PrGraph::GitHubPrCi.new(runner: runner).publish(repo: "acme/app", worktree: dir, base: "main", head: "feat/x", title: "Ready PR", body_file: body, draft: draft)]
  end

  def ready_manifest(is_draft:)
    {"repository" => {"id" => "R_1", "name_with_owner" => "acme/app"},
     "pull_request" => {"id" => "PR_7", "number" => 7, "base_ref" => "main", "head_ref" => "feat/x", "head_sha" => SHA, "is_draft" => is_draft, "state" => "open"}}
  end
end

class BotReviewerWaitTest < Minitest::Test
  SHA = "b" * 40
  FakeContext = Data.define(:run, :node, :attempt)
  FakeCoordinator = Struct.new(:notes) do
    def partial(_node, attempt_id:, note:) = notes << [attempt_id, note]
  end
  FakeRun = Data.define(:config, :coordinator) do
    def check_cancelled! = nil
  end

  def test_returns_immediately_when_no_reviewers_configured
    context, calls = build_context({}), 0
    result = waiter(context).wait { calls += 1; {"feedback" => []} }
    assert_equal [1, {"feedback" => []}], [calls, result]
  end

  def test_polls_until_configured_bot_posts_review_for_candidate
    context, slept = build_context("bot_reviewers" => ["devin-ai-integration[bot]"], "bot_review_timeout" => 60, "poll_seconds" => 15), []
    responses = [{"feedback" => []}, {"feedback" => [review_item(sha: "c" * 40)]}, {"feedback" => [review_item(sha: SHA)]}]
    result = waiter(context, sleeper: ->(sec) { slept << sec }).wait { responses.shift }
    assert_equal [[15, 15], 2, SHA], [slept, context.run.coordinator.notes.size, result.dig("feedback", 0, "relevant_sha")]
  end

  def test_accepts_fresh_issue_comment_from_reviewer
    context = build_context("bot_reviewers" => ["devin-ai-integration[bot]"], "bot_review_timeout" => 30, "poll_seconds" => 15)
    comment = {"kind" => "issue_comment", "remote_state" => "active", "relevant_sha" => nil, "updated_at" => "2026-12-20T00:05:00Z", "author" => {"login" => "devin-ai-integration[bot]"}}
    assert_equal "issue_comment", waiter(context).wait { {"feedback" => [comment]} }.dig("feedback", 0, "kind")
  end

  def test_raises_when_bot_reviewer_does_not_arrive_within_timeout
    context = build_context("bot_reviewers" => ["devin-ai-integration[bot]"], "bot_review_timeout" => 30, "poll_seconds" => 15)
    error = assert_raises(Giraffe::Error) { waiter(context).wait { {"feedback" => []} } }
    assert_includes error.message, "devin-ai-integration[bot]"
  end

  private

  def build_context(config)
    FakeContext.new(run: FakeRun.new(config: config, coordinator: FakeCoordinator.new([])), node: "BOT-FEEDBACK", attempt: "att-1")
  end

  def waiter(context, sleeper: ->(_) {})
    Giraffe::Steps::BotFeedback::ReviewerWait.new(context, candidate: SHA, since_at: "2026-12-20T00:00:00Z", sleeper: sleeper)
  end

  def review_item(sha:)
    {"kind" => "review", "remote_state" => "active", "relevant_sha" => sha, "updated_at" => "2026-12-20T00:02:00Z", "author" => {"login" => "devin-ai-integration[bot]"}}
  end
end
