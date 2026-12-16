# frozen_string_literal: true

require "json"
require "minitest/autorun"
require "open3"
require "rbconfig"
require "tmpdir"

class CliUtf8LocaleTest < Minitest::Test
  BIN = File.expand_path("../bin/giraffe", __dir__)
  C_LOCALE = {"LC_ALL" => "C", "LANG" => "C", "LC_CTYPE" => "C"}.freeze
  UNSET_LOCALE = {"LC_ALL" => nil, "LANG" => nil, "LC_CTYPE" => nil}.freeze

  def setup
    @dir = Dir.mktmpdir
    @repo = File.join(@dir, "repo")
    init_repo(@repo)
    @config_path = File.join(@dir, "giraffe.json")
    File.write(@config_path, JSON.pretty_generate(
      "repo" => @repo,
      "runs_dir" => File.join(@dir, "runs"),
      "github_repo" => "example/app",
      "base" => "HEAD",
      "pr_base" => "main",
      "runner" => "scripted",
      "store" => "local",
      "checks" => [["true"]],
      "spec_command" => ["ruby", "{spec}"],
      "profiles" => {},
      "workflow" => {
        "nodes" => [
          {"id" => "w-qa", "kind" => "question", "name" => "Sign off — QA", "before" => "PUBLISH", "after" => [], "prompt" => "Approve café?"}
        ]
      }
    ), encoding: Encoding::UTF_8)
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def test_control_start_and_project_preview_handle_utf8_under_c_and_unset_locale
    ticket_path = File.join(@dir, "ticket.json")
    File.write(ticket_path, JSON.generate("id" => "GIR-999", "title" => "Don’t crash — Unicode", "description" => "Handles café → UTF-8"), encoding: Encoding::UTF_8)
    project_path = File.join(@dir, "project.json")
    File.write(project_path, JSON.generate(
      "project" => {"id" => "proj-1", "name" => "Q1 — Launch"},
      "milestones" => [{"id" => "ms-1", "name" => "Phase 1 — Café", "issue_ids" => ["GIR-999"]}],
      "issues" => [{"id" => "GIR-999", "title" => "Don’t crash — Unicode", "milestone_id" => "ms-1"}],
      "blockers" => []
    ), encoding: Encoding::UTF_8)

    [C_LOCALE, UNSET_LOCALE].each do |env|
      out, err, status = run_cli(env, "control", "--config", @config_path, stdin: JSON.generate("action" => "workflows"))
      assert status.success?, "control failed under #{env.inspect}: #{err}"
      payload = JSON.parse(out)
      assert_kind_of Array, payload.fetch("entries")
      assert_equal "Sign off — QA", payload.dig("entries", 0, "plan", "nodes", 0, "name")

      out, err, status = run_cli(env, "project_preview", "--project-file", project_path)
      assert status.success?, "project_preview failed under #{env.inspect}: #{err}"
      preview = JSON.parse(out)
      assert_equal "Q1 — Launch", preview.dig("project", "name")

      out, err, status = run_cli(env, "start", "--ticket-file", ticket_path, "--config", @config_path, "--dry-run")
      assert status.success?, "start --dry-run failed under #{env.inspect}: #{err}"
      started = JSON.parse(out)
      assert_equal "dry_run", started.fetch("status")
      assert_equal "GIR-999", started.fetch("ticket")
    end
  end

  def test_control_accepts_utf8_stdin_and_workflow_store_reads_utf8_under_c_locale
    out, err, status = run_cli(C_LOCALE, "control", "--config", @config_path, stdin: JSON.generate("action" => "workflows"))
    assert status.success?, "control workflows failed under LC_ALL=C: #{err}"
    revision = JSON.parse(out).fetch("revision")

    template = {
      "id" => "qa-utf8",
      "name" => "QA — Café Flow",
      "scope" => "repository",
      "version" => 0,
      "parent" => "default",
      "finish" => "PUBLISH",
      "settings" => {},
      "nodes" => [{"id" => "w-signoff", "kind" => "question", "name" => "Sign off — QA", "before" => "PUBLISH", "after" => [], "prompt" => "Approve café?"}]
    }
    out, err, status = run_cli(C_LOCALE, "control", "--config", @config_path, stdin: JSON.generate("action" => "validate_workflow", "template" => template))
    assert status.success?, "control validate_workflow failed under LC_ALL=C: #{err}"
    assert_equal "QA — Café Flow", JSON.parse(out).fetch("name")

    out, err, status = run_cli(C_LOCALE, "control", "--config", @config_path, stdin: JSON.generate("action" => "save_workflow", "template" => template, "revision" => revision))
    assert status.success?, "control save_workflow failed under LC_ALL=C: #{err}"

    out, err, status = run_cli(C_LOCALE, "control", "--config", @config_path, stdin: JSON.generate("action" => "workflows"))
    assert status.success?, "control workflows reload failed under LC_ALL=C: #{err}"
    saved = JSON.parse(out).fetch("entries").find { |row| row.dig("plan", "id") == "qa-utf8" }
    assert_equal "QA — Café Flow", saved&.dig("plan", "name")
  end

  private

  def run_cli(env, *args, stdin: nil)
    out, err, status = Open3.capture3(env, RbConfig.ruby, BIN, *args, stdin_data: stdin, binmode: true)
    [out.force_encoding(Encoding::UTF_8), err.force_encoding(Encoding::UTF_8), status]
  end

  def init_repo(path)
    FileUtils.mkdir_p(path)
    system("git", "-C", path, "init", "-q", exception: true)
    system("git", "-C", path, "config", "user.email", "test@example.com", exception: true)
    system("git", "-C", path, "config", "user.name", "Test", exception: true)
    File.write(File.join(path, "README.md"), "hello\n")
    system("git", "-C", path, "add", "README.md", exception: true)
    system("git", "-C", path, "commit", "-q", "-m", "init", exception: true)
  end
end
