# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "securerandom"
require "tmpdir"
require_relative "../../lib/giraffe/harness"
require_relative "../../lib/giraffe/controller"
require_relative "../../lib/giraffe/control"
require_relative "../../lib/giraffe/observer"
require_relative "../../lib/giraffe/graph_view"

module WorkflowLiveGateSupport
  ROOT = File.expand_path("../..", __dir__)
  GATE = "w-human-approval-before-publish"
  CLAUSES = %w[outcome:greeting constraint:input].freeze
  Invalid = Giraffe::Workflows::Invalid
  Conflict = Giraffe::Workflows::Conflict

  class FakeGitHub
    attr_reader :calls

    def initialize = (@calls = [])

    def publish(**args)
      calls << args
      sha = Giraffe::Git.new.head(args.fetch(:worktree))
      {"schema_version" => 1, "action" => "created", "observed_at" => "2026-10-31T12:00:00Z", "repository" => {"id" => "repo-1", "name_with_owner" => "example/app"},
       "pull_request" => {"id" => "pr-1", "number" => 12, "url" => "https://github.com/example/app/pull/12", "base_ref" => args[:base], "head_ref" => args[:head],
                          "head_sha" => sha, "is_draft" => true, "state" => "open", "updated_at" => "2026-10-31T12:00:00Z"}}
    end
  end

  module Fixtures
    def setup
      @tmp = Dir.mktmpdir("giraffe-live-gate-")
      @repo, @git, @command, @github = File.join(tmp, "app"), Giraffe::Git.new, Giraffe::Command.new, FakeGitHub.new
      init_repo
      init_fake_temper
    end

    def teardown
      return unless tmp
      ENV.replace(old_env)
      FileUtils.remove_entry(tmp)
    end

    private

    attr_reader :tmp, :repo, :git, :command, :origin, :old_env, :github

    def init_repo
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

    def init_fake_temper
      @old_env = ENV.to_h
      ENV["FAKE_TEMPER_CONTEXT"] = File.join(tmp, "temper.json")
      ENV["FAKE_TEMPER_LOG"] = File.join(tmp, "temper.log")
      ENV["PR_GRAPH_TEMPER_BIN"] = File.join(ROOT, "evals/fixtures/fake_temper.rb")
      File.write(ENV["FAKE_TEMPER_CONTEXT"], JSON.generate("context" => "+test/runs", "rows" => [], "contents" => {}, "artifacts" => [], "shapes" => {}))
    end

    def config(**overrides)
      attrs = overrides.transform_keys(&:to_s)
      workflow = {"finish" => "PUBLISH"}.merge(attrs.delete("workflow") || {})
      Giraffe::Config.new(base_config_data.merge("workflow" => workflow).merge(attrs).compact)
    end

    def base_config_data
      Giraffe::Config::DEFAULTS.merge(
        "store" => "local", "repo" => repo, "runs_dir" => File.join(tmp, "runs"), "github_repo" => "example/app", "base" => "origin/main",
        "sandbox_checks" => false, "checks" => [[RbConfig.ruby, "-e", "abort 'wrong greeting' unless File.read('app.rb').include?('fixed')"]],
        "spec_command" => [RbConfig.ruby, "{spec}"], "runner" => "scripted", "context" => "+test/runs")
    end

    def ticket = {"id" => "DEMO-1", "title" => "Show the requested greeting", "description" => "Show fixed and preserve existing inputs."}

    def script
      {"triage" => [triage_payload], "investigate" => Array.new(3) { {"questions" => [], "summary" => "Greeting is in app.rb", "findings" => []} },
       "plan" => [plan_payload], "build" => [{"output" => {"questions" => [], "summary" => "Updated greeting"}, "writes" => {"app.rb" => "puts 'fixed'\n"}}],
       "review" => [{"questions" => [], "summary" => "No blocking findings", "findings" => []}],
       "audit" => [audit_payload], "pr_body" => [{"questions" => [], "title" => "Show requested greeting", "body" => "## Description\nChanges greeting.\n\n## Notes\nExecutable checks passed."}]}
    end

    def triage_payload
      {"questions" => [], "summary" => "A requested greeting change", "ui" => false, "bug" => false, "outcome_register" => {
        "why" => "People need the requested greeting.", "actors" => [{"id" => "actor:user", "situation" => "A person reading a greeting."}],
        "positive_postconditions" => [{"id" => CLAUSES[0], "statement" => "People see the requested greeting."}],
        "negative_face" => [{"id" => CLAUSES[1], "statement" => "Existing input remains readable."}], "declared_gaps" => []}}
    end

    def plan_payload
      {"questions" => [], "ui" => false,
       "implementation_plan" => {"steps" => [{"id" => "greeting", "classification" => "CONFORM", "intent" => "Change greeting and preserve input behavior", "outcome_ids" => CLAUSES,
                                              "evidence" => [{"role" => "existing_pattern", "kind" => "codebase", "ref" => "app.rb:1", "claim" => "Greeting is emitted here"}]}]},
       "test_plan" => {"coverage" => CLAUSES.map { |id| {"outcome_id" => id, "status" => "planned", "planned_node" => "VERIFY", "strategy" => "Execute the greeting check"} }}}
    end

    def audit_payload
      {"questions" => [], "clauses" => CLAUSES.map { |id| {"clause_id" => id, "verdict" => "met", "evidence" => [{"ref" => "app.rb:1", "note" => "Executed checks pass"}]} },
       "missed" => [], "screens" => []}
    end

    def execute(subject, data: script) = Giraffe::Harness.new(subject, runner: Giraffe::Runners::Scripted.new(data), github: github).run

    def waiting_run(**overrides)
      nodes = [{"id" => "w-question", "kind" => "question", "name" => "Question", "before" => "PUBLISH", "after" => [], "prompt" => "Anything to add?"}]
      workflow = {"nodes" => nodes}.merge(overrides.delete(:workflow) || {})
      Giraffe::Run.start(config(workflow: workflow, **overrides), ticket: ticket).tap { |subject| execute(subject) }
    end

    def gated_waiting_run(**overrides)
      subject = waiting_run(**overrides)
      edit(subject, command: "confirm_edit", args: %w[approval PUBLISH], id: "gate-1")
      reloaded = reload(subject).tap { |item| answer_question(item) }
      execute(reloaded)
      reload(reloaded)
    end

    def reload(subject) = Giraffe::Run.load(subject.path)
    def journal_path(subject) = subject.path.delete_suffix(".jsonl") + ".state.jsonl"
    def journal(subject) = File.binread(journal_path(subject))
    def edit(subject, command:, args: [], id: nil) = Giraffe::Controller.new(actor: "operator", request_id: id).change(subject, command: command, args: args)
    def confirm_at_rev(subject, id:, expected_revision: 1) = Giraffe::Controller.new(actor: "operator", request_id: id, expected_revision: expected_revision).change(subject, command: "confirm_edit", args: %w[approval PUBLISH])
    def worktree(subject) = File.join(subject.directory, "worktree")
    def attempts(subject, *nodes) = subject.coordinator.snapshot["attempts"].select { |_, a| nodes.include?(a["node"]) }
    def publish_attempts(subject) = attempts(subject, "PUBLISH")
    def progress(subject) = subject.state.dig("runtime", "workflow_progress", GATE)
    def gated?(subject) = subject.workflow["nodes"].any? { |n| n["id"] == GATE }
    def approval_question(subject) = subject.state["questions"].find { |q| q["kind"] == "approval" }
    def answer_question(subject) = subject.answer(subject.state["questions"].find { |q| q["kind"] != "approval" }["id"], text: "No")
  end
end
