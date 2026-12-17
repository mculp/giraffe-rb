# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/adopt_pr_helpers"

# Verifies Adopt PR built-in workflow, Control PR resolution/validation/fetch, AdoptPr diff guard, and Completion.
class AdoptPrTest < Minitest::Test
  include AdoptPrHelpers

  def test_adopt_pr_builtin_is_reserved_inherits_repo_policy_and_blocks_cli_ticket_start
    plan = Giraffe::Workflows::Library.new(config).resolve("adopt-pr")
    assert_equal ["adopt-pr", "Adopt PR", "PLAN", %w[TRIAGE WORKTREE INVESTIGATE REPRODUCE PLAN]],
                 [plan["id"], plan["name"], plan["finish"], plan["steps"]]
    assert_raises(Giraffe::Workflows::Invalid) { Giraffe::CliOptions.new(%w[start --workflow adopt-pr DEMO-1]).parse }
    assert_adopt_pr_policy_inheritance
  end

  def test_pull_request_resolver_validates_same_repo_formats_context_and_rejects_bad_prs
    base, head = git_in(repo, "rev-parse", "HEAD"), "a" * 40
    cmd = fake_gh_command(pr: sample_pr(base: base, head: head), threads: sample_thread("Private thread"))
    ticket, meta = Giraffe::Control::PullRequest.new(config, command: cmd).resolve("number" => 42, "repository" => "example/app")
    assert_equal ["PR-42", head, base], [ticket["id"], meta["head_sha"], meta["base_sha"]]
    ["Private PR body", "Private comment", "Private review note", "Private thread"].each { |s| assert_includes ticket["description"], s }
  end

  def test_pull_request_verifier_rejects_cross_repo_closed_or_mismatched_prs
    base, head = git_in(repo, "rev-parse", "HEAD"), "a" * 40
    verifier = Giraffe::Control::PullRequestVerifier.new(config, command: fake_gh_command(pr: {}, threads: []))
    [{"isCrossRepository" => true}, {"state" => "CLOSED"}, {"url" => "https://github.com/other/app/pull/42"}].each do |bad|
      assert_raises(Giraffe::Control::Refusal) { verifier.verify!(sample_pr(base: base, head: head, overrides: bad), number: 42) }
    end
  end

  def test_control_review_rejects_mismatched_workflow_and_injected_keys
    ticket = {"id" => "DEMO-1", "title" => "Title", "description" => "Body"}
    assert_raises(Giraffe::Workflows::Invalid) { Giraffe::Control::Review.new(config, input: {"action" => "review", "pull_request" => {"number" => 42}}).call }
    assert_raises(Giraffe::Workflows::Invalid) { Giraffe::Control::Review.new(config, input: {"action" => "review", "ticket" => ticket, "workflow_id" => "adopt-pr"}).call }
    assert_raises(Giraffe::Control::Refusal) { Giraffe::Control::Review.new(config, input: {"action" => "review", "ticket" => ticket, "pull_request" => {"number" => 42}}) }
  end

  def test_adopt_pr_run_creation_diff_guard_and_completion_observer
    head = git_in(repo, "rev-parse", "HEAD")
    plan = Giraffe::Workflows::Library.new(config).resolve("adopt-pr")
    pinned = Giraffe::Config.new(config.data.merge("base" => head), resolved: true).pinned(plan)
    ticket = {"id" => "PR-42", "title" => "Fix adopt", "pull_request" => {"repository" => "example/app", "number" => 42, "base_sha" => head, "head_sha" => head}}
    assert_adopt_run_and_completion(pinned, ticket: ticket)
  end

  def test_adopt_pr_diff_stops_when_text_diff_hits_command_limit
    head = git_in(repo, "rev-parse", "HEAD")
    plan = Giraffe::Workflows::Library.new(config).resolve("adopt-pr")
    pinned = Giraffe::Config.new(config.data.merge("base" => head), resolved: true).pinned(plan)
    run = Giraffe::Run.start(pinned, ticket: {"id" => "PR-42", "title" => "Big", "pull_request" => {"base_sha" => head, "head_sha" => head}}, deferred: true)
    assert_raises(Giraffe::Error) { Giraffe::Workflows::AdoptPr.diff(overflow_context(run, head: head)) }
  end

  def test_pull_request_fetch_downloads_missing_commit_without_touching_local_refs
    remote = File.join(dir, "remote")
    git_in(dir, "clone", "--quiet", repo, remote)
    git_in(remote, "checkout", "-q", "-b", "feat/adopt")
    commit_in(remote, message: "head")
    assert_fetch_object_only(remote, head: git_in(remote, "rev-parse", "HEAD"))
  end

  private

  OverflowGit = Struct.new(:head_sha) do
    def head(_tree) = head_sha
    def resolve_commit(_tree, ref:) = ref
    def text_diff(_tree, base:, head:) = raise(Giraffe::CommandLimit, "output limit")
  end

  def overflow_context(run, head:)
    Struct.new(:run, :base_sha, :worktree, :git).new(run, head, repo, OverflowGit.new(head))
  end

  def assert_fetch_object_only(remote, head:)
    git_in(repo, "remote", "add", "origin", remote)
    before = [git_in(repo, "rev-parse", "HEAD"), git_in(repo, "for-each-ref")]
    pr = {"base_sha" => git_in(repo, "rev-parse", "HEAD"), "head_sha" => head}
    assert_raises(Giraffe::Control::Refusal) { Giraffe::Control::PullRequestFetch.new(config, git: Giraffe::Git.new, pull_request: pr).ensure_commits! }
    assert_equal before, [git_in(repo, "rev-parse", "HEAD"), git_in(repo, "for-each-ref")]
  end

  def assert_adopt_pr_policy_inheritance
    policy = {"settings" => {"TRIAGE" => {"prompt" => "R" * 2000}}}
    lib = Giraffe::Workflows::Library.new(Giraffe::Config.new(config.data.merge("workflow" => policy), resolved: true))
    assert lib.resolve("adopt-pr").dig("settings", "TRIAGE", "prompt").start_with?("#{'R' * 2000}\n")
    assert_raises(Giraffe::Workflows::Invalid) { lib.validate(Giraffe::Workflows::Compiler::ADOPT_PR.merge("version" => 0)) }
  end

  def assert_adopt_run_and_completion(pinned, ticket:)
    run = Giraffe::Run.start(pinned, ticket: ticket, deferred: true)
    assert_equal "adopt", run.events.first["entry"]
    run.update(status: "delivered")
    Giraffe::Completion.new(run).record
    assert_observed_adopt_completion(run)
  end

  def assert_observed_adopt_completion(run)
    observed = Giraffe::Observer.new(root).read(run.id)["run"]
    assert_equal [42, "delivered"], [observed.dig("ticket", "pull_request", "number"), observed.dig("completion", "status")]
  end
end
