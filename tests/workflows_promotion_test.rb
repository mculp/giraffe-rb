# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "open3"
require "rbconfig"
require_relative "../lib/giraffe/harness"
require_relative "../lib/giraffe/control"
require_relative "../lib/giraffe/controller"
require_relative "../lib/giraffe/graph_view"
require_relative "../lib/giraffe/workflows/promotion"
require_relative "../lib/giraffe/workflows/edit"

class WorkflowsPromotionTest < Minitest::Test
  Promotion = Giraffe::Workflows::Promotion
  Edit = Giraffe::Workflows::Edit
  Invalid = Giraffe::Workflows::Invalid
  Contract = Giraffe::Workflows::Contract
  CLI = File.expand_path("../bin/giraffe", __dir__)
  RUN_ID = "11111111-1111-4111-8111-111111111111"

  class FakeGitHub
    attr_reader :calls, :edits, :ci_asked

    def initialize
      @calls, @edits, @ci_asked = [], [], []
    end

    def publish(**args)
      @calls << args
      @body ||= File.read(args.fetch(:body_file))
      sha = Giraffe::Git.new.head(args.fetch(:worktree))
      @published = {
        "schema_version" => 1, "action" => "created", "observed_at" => "2026-10-31T12:00:00Z",
        "repository" => {"id" => "repo-1", "name_with_owner" => "example/app"},
        "pull_request" => {"id" => "pr-1", "number" => 12, "url" => "https://github.com/example/app/pull/12",
                           "base_ref" => args[:base], "head_ref" => args[:head], "head_sha" => sha,
                           "is_draft" => true, "state" => "open", "updated_at" => "2026-10-31T12:00:00Z"}
      }
    end

    def reconcile_pr(repo:, pr_number:)
      @published
    end

    def read_pr_body(**) = @body

    def reconcile_ci(repo:, pr_number:, candidate_sha:, wake_id:)
      @ci_asked << candidate_sha
      at = "2026-10-31T12:00:00Z"
      check = {"provider" => "github-check", "provider_identity" => "github", "logical_id" => "check:github:ci",
               "run_id" => "check-run:1", "attempt" => 1, "revision" => "a" * 64, "head_sha" => candidate_sha,
               "state" => "passed", "terminal" => true, "supersedes_run_id" => nil, "started_at" => at,
               "completed_at" => at, "details_url" => "https://example.test/ci"}
      {"schema_version" => 1, "observed_at" => at, "repository_id" => "repo-1", "pull_request_id" => "pr-1",
       "pr_number" => pr_number, "candidate_sha" => candidate_sha, "wake_id" => wake_id, "overall" => "passed",
       "authoritative_run_ids" => ["check-run:1"], "checks" => [check]}
    end

    def edit_pr_body(repo:, pr_number:, body_file:)
      @edits << (@body = File.read(body_file))
      {"pr_number" => pr_number, "edited" => true}
    end
  end

  class CleanFeedback
    def reconcile(repo:, pr_number:, candidate_sha:, wake_id:, baseline_at:, previous: nil, decisions: nil)
      {"schema_version" => 1, "author_policy_version" => 1, "baseline_at" => baseline_at, "observed_at" => "2026-10-31T12:00:00Z",
       "repository_id" => "repo-1", "pull_request_id" => "pr-1", "pr_number" => pr_number, "candidate_sha" => candidate_sha,
       "wake_id" => wake_id, "overall" => "clean", "feedback" => [], "threads" => [], "ledger" => []}
    end

    def review_threads(repo:, pr_number:) = []
    def reply_to_feedback(**) = nil
  end

  def setup
    @tmp = Dir.mktmpdir("giraffe-promote-test-")
    @repo = File.join(@tmp, "app")
    @git = Giraffe::Git.new
    @command = Giraffe::Command.new
    Dir.mkdir(@repo)
    @git.call(@repo, "init", "-b", "main")
    @git.call(@repo, "config", "user.name", "Giraffe Test")
    @git.call(@repo, "config", "user.email", "giraffe@example.test")
    File.write(File.join(@repo, "app.rb"), "puts 'base'\n")
    @git.commit(@repo, message: "base")
    @origin = File.join(@tmp, "origin.git")
    @command.run!(["git", "init", "--bare", @origin], cwd: @tmp)
    @git.call(@repo, "remote", "add", "origin", @origin)
    @git.call(@repo, "push", "-u", "origin", "main")
    @config = Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => @repo, "runs_dir" => File.join(@tmp, "runs"),
      "github_repo" => "example/app", "base" => "origin/main", "sandbox_checks" => false,
      "checks" => [[RbConfig.ruby, "-e", "abort 'wrong greeting' unless File.read('app.rb').include?('fixed')"]],
      "spec_command" => [RbConfig.ruby, "{spec}"], "runner" => "scripted"
    ))
    @draft_plan = Giraffe::Workflows::Library.new(@config).resolve("giraffe-draft-pr")
    @done_plan = Giraffe::Workflows::Library.new(@config).resolve("default")
  end

  def teardown = FileUtils.remove_entry(@tmp)

  def ticket = {"id" => "DEMO-86", "title" => "Promote draft PR to done", "description" => "Continue after draft PR."}
  def clauses = %w[outcome:greeting constraint:input]

  def script
    triage = {"questions" => [], "summary" => "Greeting change", "ui" => false, "bug" => false, "outcome_register" => {
      "why" => "Show fixed greeting.", "actors" => [{"id" => "actor:user", "situation" => "Reads greeting."}],
      "positive_postconditions" => [{"id" => clauses[0], "statement" => "Shows fixed greeting."}],
      "negative_face" => [{"id" => clauses[1], "statement" => "Preserves input."}], "declared_gaps" => []
    }}
    {"triage" => [triage], "investigate" => Array.new(3) { {"questions" => [], "summary" => "In app.rb", "findings" => []} },
     "plan" => [{"questions" => [], "ui" => false,
       "implementation_plan" => {"steps" => [{"id" => "greeting", "classification" => "CONFORM", "intent" => "Update greeting",
         "outcome_ids" => clauses, "evidence" => [{"role" => "existing_pattern", "kind" => "codebase", "ref" => "app.rb:1", "claim" => "Greeting here"}]}]},
       "test_plan" => {"coverage" => clauses.map { |id| {"outcome_id" => id, "status" => "planned", "planned_node" => "VERIFY", "strategy" => "Check greeting"} }}}],
     "build" => [{"output" => {"questions" => [], "summary" => "Updated greeting"}, "writes" => {"app.rb" => "puts 'fixed'\n"}}],
     "review" => [{"questions" => [], "summary" => "No blocking findings", "findings" => []}],
     "audit" => [{"questions" => [], "clauses" => clauses.map { |id| {"clause_id" => id, "verdict" => "met", "evidence" => [{"ref" => "app.rb:1", "note" => "Passed"}]} }, "missed" => [], "screens" => []}],
     "pr_body" => [{"questions" => [], "title" => "Update greeting", "body" => "## Description\nUpdated greeting."}]}
  end

  def start_draft_pr_run
    github = FakeGitHub.new
    feedback = CleanFeedback.new
    pinned = @config.pinned(@draft_plan)
    run = Giraffe::Run.start(pinned, ticket: ticket)
    runner = Giraffe::Runners::Scripted.new(script)
    Giraffe::Harness.new(run, runner: runner, github: github, feedback: feedback).run
    [Giraffe::Run.load(run.path), github, feedback]
  end

  def test_workflow_chain_accepts_promotion_and_preserves_base_digest_and_restore
    promoted = Promotion.grow(@draft_plan)
    assert_equal "DONE", promoted["finish"]
    assert_equal @draft_plan["digest"], promoted["base_digest"]
    assert_equal @draft_plan["steps"], promoted["steps"].first(@draft_plan["steps"].size)
    assert_equal %w[CI-WATCH BOT-FEEDBACK VALIDATE REVIEW-APP DESC-SYNC DONE], promoted["steps"].drop(@draft_plan["steps"].size)
    marker = {"id" => 2, "parent_revision_id" => 1, "actor" => "operator", "request_id" => "req-p1", "run_id" => RUN_ID,
              "promotion" => {"from" => "PUBLISH", "to" => "DONE"}}
    row1 = {"version" => 1, "run_id" => RUN_ID, "revision" => 1, "status" => "draft_pr", "config" => {"workflow_snapshot" => @draft_plan}}
    row2 = {"version" => 1, "run_id" => RUN_ID, "revision" => 2, "status" => "paused", "workflow_revision" => marker,
            "config" => {"workflow_snapshot" => promoted}, "runtime" => {"sync_checkpoint" => {"workflow_chain" => [
              {"id" => 1, "snapshot" => @draft_plan, "revision" => nil},
              {"id" => 2, "snapshot" => promoted, "revision" => marker}
            ]}}}
    chain = Giraffe::RunState.workflow_chain([row1, row2])
    assert_equal 2, chain.size
    assert_equal @draft_plan, Giraffe::RunState.workflow_at([row1, row2], position: 0)
    assert_equal promoted, Giraffe::RunState.workflow_at([row1, row2], position: 1)
    assert_equal 2, Giraffe::RunState.restore_rows(row2).size

    # Gate progress subjects stay anchored to revision 1's digest across promotion.
    graph = {"artifacts" => [], "attempts" => {}, "edges" => []}
    node = {"id" => "w-x", "before" => "BUILD"}
    before = Giraffe::Workflows::Progress.new(state: {"config" => row1["config"]}, graph: graph).subject(node)
    after = Giraffe::Workflows::Progress.new(state: {"config" => row2["config"]}, graph: graph).subject(node)
    assert_equal before, after
  end

  def test_workflow_chain_accepts_promotion_after_live_gate_insertion_and_rejects_tampering
    proposal = Edit.propose({"status" => "running", "snapshot" => @draft_plan, "revision" => 1, "attempts" => {}, "events" => []}, node_type: "approval", before: "PUBLISH")
    gated = proposal["snapshot"]
    promoted = Promotion.grow(gated)
    assert_equal @draft_plan["digest"], promoted["base_digest"]
    assert_includes promoted["steps"], "w-human-approval-before-publish"
    assert_equal "DONE", promoted["steps"].last
    m2 = {"id" => 2, "parent_revision_id" => 1, "actor" => "op", "request_id" => "r2", "run_id" => RUN_ID,
          "insertion_point" => proposal["insertion_point"]}
    m3 = {"id" => 3, "parent_revision_id" => 2, "actor" => "op", "request_id" => "r3", "run_id" => RUN_ID,
          "promotion" => {"from" => "PUBLISH", "to" => "DONE"}}
    row = ->(rev, snap, extra = {}) { {"version" => 1, "run_id" => RUN_ID, "revision" => rev, "config" => {"workflow_snapshot" => snap}}.merge(extra) }
    rows = [row.(1, @draft_plan), row.(2, gated, "workflow_revision" => m2), row.(3, promoted, "workflow_revision" => m3)]
    assert_equal 3, Giraffe::RunState.workflow_chain(rows).size

    # Reject tampered promotions: altered nodes, bad digest, wrong from/to, pre-delivery contract, or forked parent.
    tamper = lambda do |mutator|
      copy = Marshal.load(Marshal.dump(rows))
      mutator.call(copy)
      assert_raises(Giraffe::Error) { Giraffe::RunState.latest(copy) }
    end
    tamper.call(->(r) { r[2]["workflow_revision"]["promotion"] = {"from" => "VERIFY", "to" => "DONE"} })
    tamper.call(->(r) { r[2]["workflow_revision"]["parent_revision_id"] = 1 })
    tamper.call(->(r) { r[2]["config"]["workflow_snapshot"]["digest"] = "0" * 64 })
    tamper.call(->(r) { r[2]["config"]["workflow_snapshot"]["nodes"] = [] })
    tamper.call(->(r) { r[2]["config"]["workflow_snapshot"]["steps"] = promoted["steps"] - ["CI-WATCH"] })
    pre_delivery = @draft_plan.merge("contract" => Contract::PRE_DELIVERY_SIGNATURE)
    pre_promoted = Promotion.grow(pre_delivery)
    bad_pre = [row.(1, pre_delivery), row.(2, pre_promoted, "workflow_revision" => m3.merge("id" => 2, "parent_revision_id" => 1))]
    assert_raises(Giraffe::Error) { Giraffe::RunState.latest(bad_pre) }
  end

  def test_finished_draft_pr_run_promotes_and_resumes_through_done_without_duplicate_pr
    run, github, feedback = start_draft_pr_run
    assert_equal "draft_pr", run.state["status"]
    assert_equal 1, github.calls.length
    assert_equal "PUBLISH", run.workflow["finish"]

    # Control advertises promote on a confirmed finished draft PR run.
    control = Giraffe::Control.new(@config)
    observed = control.call("action" => "observe", "id" => run.id).fetch("run")
    assert_equal ["promote"], observed["actions"]
    assert_equal 1, observed["workflow_revision_id"]

    # Promote appends workflow revision 2 and pauses the run; replaying same request_id is idempotent.
    outcome = Promotion.promote!(run, actor: "operator", request_id: "promote-1")
    assert_equal "accepted", outcome["status"]
    assert_equal 2, outcome["revision"]
    assert_equal "DONE", outcome["finish"]
    assert_equal "paused", run.state["status"]
    assert_equal 2, run.workflow_revision_id
    replayed = Promotion.promote!(run, actor: "operator", request_id: "promote-1")
    assert replayed["replayed"]
    assert_equal 2, replayed["revision"]

    # Conflicting request_id reuse across promotion and gate insertion is rejected cleanly.
    assert_raises(Invalid) { Edit.confirm!(run, actor: "operator", request_id: "promote-1") }
    assert_raises(Invalid) { Promotion.promote!(run, actor: "operator", request_id: "promote-2") }

    # Resume runs CI-WATCH..DONE on the same graph and PR without re-running PUBLISH.
    runner = Giraffe::Runners::Scripted.new({})
    Giraffe::Harness.new(run, runner: runner, github: github, feedback: feedback).run
    final = Giraffe::Run.load(run.path)
    assert_equal "delivered", final.state["status"]
    assert_equal 1, github.calls.length, "PUBLISH must not run a second time or create a duplicate draft PR"
    assert github.ci_asked.any?, "CI-WATCH reconciled CI for the promoted run"
    nodes = Giraffe::GraphView.new(final).snapshot.fetch("nodes").to_h { |n| [n["id"], n["status"]] }
    %w[PUBLISH CI-WATCH BOT-FEEDBACK DESC-SYNC DONE].each { |id| assert_equal "completed", nodes[id], id }
    after_obs = control.call("action" => "observe", "id" => run.id).fetch("run")
    assert_empty after_obs["actions"]
    assert_equal "delivered", after_obs["status"]
    assert_equal 2, after_obs["workflow_revision_id"]
  end

  def test_ineligible_and_stale_promote_requests_are_refused_without_mutating_state
    run, _github, _feedback = start_draft_pr_run
    rows_before = run.store.read_states.size
    control = Giraffe::Control.new(@config)

    # Stale revision fails cleanly before mutating anything.
    assert_raises(Giraffe::Error) do
      control.call("action" => "promote", "id" => run.id, "revision" => run.state["revision"] + 99,
                   "request_id" => "22222222-2222-4222-8222-222222222222")
    end
    assert_equal rows_before, run.store.read_states.size

    # Read-only restored runs never expose promote and refuse it.
    File.write(Giraffe::LocalStore.sibling(run.path, ".inspected.json"), JSON.generate("read_only" => true))
    observed = control.call("action" => "observe", "id" => run.id).fetch("run")
    assert_empty observed["actions"]
    assert_raises(Giraffe::Control::Refusal) do
      control.call("action" => "promote", "id" => run.id, "revision" => run.state["revision"],
                   "request_id" => "33333333-3333-4333-8333-333333333333")
    end
    File.unlink(Giraffe::LocalStore.sibling(run.path, ".inspected.json"))

    # CLI refuses promote on an already-DONE / unfinished run without claiming the request receipt.
    unfinished = Giraffe::Run.start(@config.pinned(@done_plan), ticket: ticket)
    _out, err, status = Open3.capture3(RbConfig.ruby, CLI, "promote", unfinished.path, "--request-id", "req-bad")
    refute status.success?
    assert_match(/already continues to Done/, err)
    receipts = Dir.glob(File.join(unfinished.directory, ".requests", "*"))
    assert receipts.all? { |path| File.size(path).zero? }
  end
end
