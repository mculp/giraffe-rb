# frozen_string_literal: true

require "minitest/autorun"
require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../lib/giraffe/config"
require_relative "../lib/giraffe/graph_view"

# A Reproduce that recorded not_applicable reads as Skipped, while the coordinator still treats it as done.
class NotApplicableStepTest < Minitest::Test
  REASON = "Ticket triage identifies a feature, not a reported defect."

  def setup
    @tmp = Dir.mktmpdir("not-applicable-")
    @tree = File.join(@tmp, "worktree")
    FileUtils.mkdir_p(@tree)
    @base = commit_base
    @ticket = {"id" => "DEMO-1", "title" => "Show a greeting", "description" => "Show hello."}
    @run = Giraffe::Run.start(config, ticket: @ticket)
  end

  def teardown = FileUtils.remove_entry(@tmp)

  def test_a_not_applicable_reproduction_is_skipped_with_its_reason_and_downstream_stays_satisfied
    reproduce("status" => "not_applicable", "base_sha" => @base, "reason" => REASON)
    snapshot = Giraffe::GraphView.new(@run).snapshot
    row = row_for(snapshot, "REPRODUCE")
    assert_equal ["skipped", REASON, "completed"], row.values_at("run_state", "reason", "status")
    assert_equal({"rule" => "not_applicable", "reason" => REASON}, row["skip"])
    assert_equal ["pending", "ready for the runner"], row_for(snapshot, "PLAN").values_at("run_state", "reason")
    assert_empty row_for(snapshot, "PLAN")["blocked_reasons"]
  end

  def test_a_reproduction_that_ran_still_reads_as_completed
    reproduce("status" => "not_reproduced", "base_sha" => @base, "steps" => ["Open the page"], "expected" => "A greeting", "observed" => "A greeting",
              "evidence" => [{"command" => "run", "excerpt" => "ok"}], "reason" => "It works.")
    row = row_for(Giraffe::GraphView.new(@run).snapshot, "REPRODUCE")
    assert_equal ["completed", "result recorded"], row.values_at("run_state", "reason")
    refute row.key?("skip")
  end

  private

  def row_for(snapshot, id) = snapshot["nodes"].find { |node| node["id"] == id }

  def config
    repo = File.join(@tmp, "app")
    Dir.mkdir(repo)
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge("store" => "local", "repo" => repo, "runs_dir" => File.join(@tmp, "runs"),
      "github_repo" => "example/app", "checks" => [[RbConfig.ruby, "-e", "exit 0"]], "spec_command" => [RbConfig.ruby, "{spec}"], "runner" => "scripted"))
  end

  def git(*args)
    out, status = Open3.capture2e("git", "-C", @tree, "-c", "user.name=t", "-c", "user.email=t@example.invalid", *args)
    raise out unless status.success?
    out.strip
  end

  def commit_base
    git("init", "-q")
    File.write(File.join(@tree, "README.md"), "x\n")
    git("add", ".")
    git("commit", "-q", "-m", "base")
    git("rev-parse", "HEAD")
  end

  def meta(family, node, attempt)
    {"family" => family, "node" => node, "attempt_id" => attempt, "producer" => "giraffe-harness", "input_sha" => @base, "candidate_sha" => nil,
     "content_type" => "application/json", "wake_id" => nil, "perspective" => "author", "covered_outcomes" => []}
  end

  def finish(node, family, content, **options)
    id = @run.coordinator.start(node, **options).fetch("attempt_id")
    @run.coordinator.put_artifact(meta(family, node, id), content: JSON.generate(content))
    @run.coordinator.complete(node, attempt_id: id)
  end

  def brief
    {"questions" => [], "summary" => "A greeting", "ui" => false, "bug" => false, "ticket" => @ticket,
     "outcome_register" => {"why" => "People need it.", "actors" => [{"id" => "actor:user", "situation" => "A reader."}],
                            "positive_postconditions" => [{"id" => "outcome:greeting", "statement" => "People see it."}],
                            "negative_face" => [{"id" => "constraint:input", "statement" => "Input stays readable."}], "declared_gaps" => []}}
  end

  def reproduce(report)
    finish("TRIAGE", "triage_brief", brief)
    finish("WORKTREE", "worktree_manifest", {"branch" => "codex/giraffe-#{@run.id}", "base_sha" => @base})
    reports = %w[ticket prior_art codebase].to_h { |name| [name, {"questions" => [], "summary" => "Read #{name}", "findings" => []}] }
    finish("INVESTIGATE", "investigation_report", {"reports" => reports})
    finish("REPRODUCE", "repro_report", report, worktree: @tree)
  end
end
