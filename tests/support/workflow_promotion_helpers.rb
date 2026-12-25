# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../../lib/giraffe/harness"
require_relative "../../lib/giraffe/control"
require_relative "../../lib/giraffe/controller"
require_relative "../../lib/giraffe/graph_view"
require_relative "../../lib/giraffe/workflows/promotion"
require_relative "../../lib/giraffe/workflows/edit"

module WorkflowPromotionSupport
  class FakeGitHub
    attr_reader :calls, :edits, :ci_asked

    def initialize = (@calls, @edits, @ci_asked = [], [], [])

    def publish(**args)
      calls << args
      @title, @body = args.fetch(:title), File.read(args.fetch(:body_file)) if body.nil?
      @published = build_pr(args, sha: Giraffe::Git.new.head(args.fetch(:worktree)))
    end

    def reconcile_pr(repo:, pr_number:) = published
    def description = self
    def read(**) = PrGraph::GitHub::Description::Live.new(title: title, body: body)

    def reconcile_ci(repo:, pr_number:, candidate_sha:, wake_id:)
      ci_asked << candidate_sha
      ci_payload(pr_number: pr_number, candidate_sha: candidate_sha, wake_id: wake_id)
    end

    def edit(pr_number:, body_file: nil, **)
      edits << (@body = File.read(body_file)) if body_file
      {"pr_number" => pr_number, "edited" => true}
    end

    private

    attr_reader :title, :body, :published

    def build_pr(args, sha:)
      {"schema_version" => 1, "action" => "created", "observed_at" => "2026-10-31T12:00:00Z", "repository" => {"id" => "repo-1", "name_with_owner" => "example/app"},
       "pull_request" => {"id" => "pr-1", "number" => 12, "url" => "https://github.com/example/app/pull/12", "base_ref" => args[:base], "head_ref" => args[:head],
                          "head_sha" => sha, "is_draft" => true, "state" => "open", "updated_at" => "2026-10-31T12:00:00Z"}}
    end

    def ci_payload(pr_number:, candidate_sha:, wake_id:)
      at = "2026-10-31T12:00:00Z"
      {"schema_version" => 1, "observed_at" => at, "repository_id" => "repo-1", "pull_request_id" => "pr-1", "pr_number" => pr_number,
       "candidate_sha" => candidate_sha, "wake_id" => wake_id, "overall" => "passed", "authoritative_run_ids" => ["check-run:1"], "checks" => [ci_check(candidate_sha, at: at)]}
    end

    def ci_check(candidate_sha, at:)
      {"provider" => "github-check", "provider_identity" => "github", "logical_id" => "check:github:ci", "run_id" => "check-run:1", "attempt" => 1,
       "revision" => "a" * 64, "head_sha" => candidate_sha, "state" => "passed", "terminal" => true, "supersedes_run_id" => nil,
       "started_at" => at, "completed_at" => at, "details_url" => "https://example.test/ci"}
    end
  end

  class CleanFeedback
    def reconcile(**args)
      {"schema_version" => 1, "author_policy_version" => 1, "baseline_at" => args.fetch(:baseline_at), "observed_at" => "2026-10-31T12:00:00Z",
       "repository_id" => "repo-1", "pull_request_id" => "pr-1", "pr_number" => args.fetch(:pr_number), "candidate_sha" => args.fetch(:candidate_sha),
       "wake_id" => args.fetch(:wake_id), "overall" => "clean", "feedback" => [], "threads" => [], "ledger" => []}
    end

    def review_threads(repo:, pr_number:) = []
    def reply_to_feedback(**) = nil
  end

  module Fixtures
    CLI = File.expand_path("../../bin/giraffe", __dir__)
    RUN_ID = "11111111-1111-4111-8111-111111111111"
    CLAUSES = %w[outcome:greeting constraint:input].freeze

    def setup
      @tmp = Dir.mktmpdir("giraffe-promote-test-")
      @repo, @git, @command = File.join(tmp, "app"), Giraffe::Git.new, Giraffe::Command.new
      init_repo_and_origin
      @config = build_config
      @draft_plan, @done_plan = Giraffe::Workflows::Library.new(config).resolve("giraffe-draft-pr"), Giraffe::Workflows::Library.new(config).resolve("default")
    end

    def teardown = FileUtils.remove_entry(tmp)

    private

    attr_reader :tmp, :repo, :git, :command, :origin, :config, :draft_plan, :done_plan

    def init_repo_and_origin
      Dir.mkdir(repo)
      git.call(repo, "init", "-b", "main")
      git.call(repo, "config", "user.name", "Giraffe Test")
      git.call(repo, "config", "user.email", "giraffe@example.test")
      commit_and_push_base
    end

    def commit_and_push_base
      File.write(File.join(repo, "app.rb"), "puts 'base'\n")
      git.commit(repo, message: "base")
      @origin = File.join(tmp, "origin.git")
      command.run!(["git", "init", "--bare", origin], cwd: tmp)
      push_origin
    end

    def push_origin
      git.call(repo, "remote", "add", "origin", origin)
      git.call(repo, "push", "-u", "origin", "main")
    end

    def build_config
      Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
        "store" => "local", "repo" => repo, "runs_dir" => File.join(tmp, "runs"), "github_repo" => "example/app", "base" => "origin/main",
        "sandbox_checks" => false, "checks" => [[RbConfig.ruby, "-e", "abort 'wrong greeting' unless File.read('app.rb').include?('fixed')"]],
        "spec_command" => [RbConfig.ruby, "{spec}"], "runner" => "scripted"))
    end

    def ticket = {"id" => "DEMO-86", "title" => "Promote draft PR to done", "description" => "Continue after draft PR."}

    def script
      {"triage" => [triage_payload], "investigate" => Array.new(3) { {"questions" => [], "summary" => "In app.rb", "findings" => []} },
       "plan" => [plan_payload], "build" => [{"output" => {"questions" => [], "summary" => "Updated greeting"}, "writes" => {"app.rb" => "puts 'fixed'\n"}}],
       "review" => [{"questions" => [], "summary" => "No blocking findings", "findings" => []}],
       "audit" => [audit_payload], "pr_body" => [{"questions" => [], "title" => "Update greeting", "body" => "## Description\nUpdated greeting."}]}
    end

    def triage_payload
      {"questions" => [], "summary" => "Greeting change", "ui" => false, "bug" => false, "outcome_register" => {
        "why" => "Show fixed greeting.", "actors" => [{"id" => "actor:user", "situation" => "Reads greeting."}],
        "positive_postconditions" => [{"id" => CLAUSES[0], "statement" => "Shows fixed greeting."}],
        "negative_face" => [{"id" => CLAUSES[1], "statement" => "Preserves input."}], "declared_gaps" => []}}
    end

    def plan_payload
      {"questions" => [], "ui" => false,
       "implementation_plan" => {"steps" => [{"id" => "greeting", "classification" => "CONFORM", "intent" => "Update greeting", "outcome_ids" => CLAUSES,
                                              "evidence" => [{"role" => "existing_pattern", "kind" => "codebase", "ref" => "app.rb:1", "claim" => "Greeting here"}]}]},
       "test_plan" => {"coverage" => CLAUSES.map { |id| {"outcome_id" => id, "status" => "planned", "planned_node" => "VERIFY", "strategy" => "Check greeting"} }}}
    end

    def audit_payload
      {"questions" => [], "clauses" => CLAUSES.map { |id| {"clause_id" => id, "verdict" => "met", "evidence" => [{"ref" => "app.rb:1", "note" => "Passed"}]} },
       "missed" => [], "screens" => []}
    end

    def start_draft_pr_run
      github, feedback = FakeGitHub.new, CleanFeedback.new
      subject = Giraffe::Run.start(config.pinned(draft_plan), ticket: ticket)
      Giraffe::Harness.new(subject, runner: Giraffe::Runners::Scripted.new(script), github: github, feedback: feedback).run
      [Giraffe::Run.load(subject.path), github, feedback]
    end
  end
end
