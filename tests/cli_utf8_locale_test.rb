# frozen_string_literal: true

require "json"
require "minitest/autorun"
require "open3"
require "rbconfig"
require "timeout"
require "tmpdir"
require_relative "support/control_utf8_cli_fixture"

class CliUtf8LocaleTest < Minitest::Test
  include ControlUtf8CliFixture

  def test_control_start_and_project_preview_handle_utf8_under_c_and_unset_locale
    ticket_path = write_ticket
    project_path = write_project
    [C_LOCALE, UNSET_LOCALE].each { |env| assert_usable_locale(env, ticket_path: ticket_path, project_path: project_path) }
  end

  # The background writer is a process of its own. A frozen run with any non-ASCII text used to stop it before its first step.
  def test_background_start_hands_off_a_run_with_utf8_text_under_c_and_unset_locale
    ticket_path = write_ticket
    [C_LOCALE, UNSET_LOCALE].each { |env| assert_background_start(env, ticket_path: ticket_path) }
  end

  private def assert_background_start(env, ticket_path:)
    out, err, status = run_cli(env, "start", "--ticket-file", ticket_path, "--config", config_path, "--background")
    assert status.success?, "start --background failed under #{env.inspect}: #{err}"
    assert_equal "accepted", JSON.parse(out).fetch("status")
    wait_for_writer(JSON.parse(out).fetch("path"))
  end

  private def wait_for_writer(path)
    File.open(File.join(File.dirname(path), "harness.lock"), File::RDWR | File::CREAT) { |lock| Timeout.timeout(30) { lock.flock(File::LOCK_EX) } }
  end

  private def assert_usable_locale(env, ticket_path:, project_path:)
    assert_control_workflows(env)
    assert_project_preview(env, project_path: project_path)
    assert_start_dry_run(env, ticket_path: ticket_path)
  end

  private def write_ticket
    path = File.join(dir, "ticket.json")
    ticket = {"id" => "GIR-999", "title" => "Don’t crash — Unicode", "description" => "Handles café → UTF-8"}
    File.write(path, JSON.generate(ticket), encoding: Encoding::UTF_8)
    path
  end

  private def write_project
    path = File.join(dir, "project.json")
    File.write(path, JSON.generate(project), encoding: Encoding::UTF_8)
    path
  end

  private def project
    {"project" => {"id" => "proj-1", "name" => "Q1 — Launch"},
     "milestones" => [{"id" => "ms-1", "name" => "Phase 1 — Café", "issue_ids" => ["GIR-999"]}],
     "issues" => [{"id" => "GIR-999", "title" => "Don’t crash — Unicode", "milestone_id" => "ms-1"}],
     "blockers" => []}
  end

  private def assert_control_workflows(env)
    out, err, status = run_cli(env, "control", "--config", config_path, stdin: JSON.generate("action" => "workflows"))
    assert status.success?, "control failed under #{env.inspect}: #{err}"
    payload = JSON.parse(out)
    assert_kind_of Array, payload.fetch("entries")
    assert_equal "Sign off — QA", payload.dig("entries", 0, "plan", "nodes", 0, "name")
  end

  private def assert_project_preview(env, project_path:)
    out, err, status = run_cli(env, "project_preview", "--project-file", project_path)
    assert status.success?, "project_preview failed under #{env.inspect}: #{err}"
    assert_equal "Q1 — Launch", JSON.parse(out).dig("project", "name")
  end

  private def assert_start_dry_run(env, ticket_path:)
    out, err, status = run_cli(env, "start", "--ticket-file", ticket_path, "--config", config_path, "--dry-run")
    assert status.success?, "start --dry-run failed under #{env.inspect}: #{err}"
    started = JSON.parse(out)
    assert_equal "dry_run", started.fetch("status")
    assert_equal "GIR-999", started.fetch("ticket")
  end
end

class CliUtf8WorkflowTest < Minitest::Test
  include ControlUtf8CliFixture

  def test_control_accepts_utf8_stdin_and_workflow_store_reads_utf8_under_c_locale
    revision = workflow_revision
    assert_validated_workflow(template)
    save_workflow(revision)
    assert_reloaded_workflow
  end

  private def template
    {"id" => "qa-utf8", "name" => "QA — Café Flow", "scope" => "repository", "version" => 0,
     "parent" => "default", "finish" => "PUBLISH", "settings" => {}, "nodes" => [question_node("w-signoff")]}
  end

  private def save_workflow(revision)
    request = {"action" => "save_workflow", "template" => template, "revision" => revision}
    _, err, status = run_cli(C_LOCALE, "control", "--config", config_path, stdin: JSON.generate(request))
    assert status.success?, "control save_workflow failed under LC_ALL=C: #{err}"
  end

  private def workflow_revision
    out, err, status = run_cli(C_LOCALE, "control", "--config", config_path, stdin: JSON.generate("action" => "workflows"))
    assert status.success?, "control workflows failed under LC_ALL=C: #{err}"
    revision = JSON.parse(out).fetch("revision")
    revision
  end

  private def assert_validated_workflow(template)
    out, err, status = run_cli(C_LOCALE, "control", "--config", config_path, stdin: JSON.generate("action" => "validate_workflow", "template" => template))
    assert status.success?, "control validate_workflow failed under LC_ALL=C: #{err}"
    assert_equal "QA — Café Flow", JSON.parse(out).fetch("name")
  end

  private def assert_reloaded_workflow
    out, err, status = run_cli(C_LOCALE, "control", "--config", config_path, stdin: JSON.generate("action" => "workflows"))
    assert status.success?, "control workflows reload failed under LC_ALL=C: #{err}"
    saved = JSON.parse(out).fetch("entries").find { |row| row.dig("plan", "id") == "qa-utf8" }
    assert_equal "QA — Café Flow", saved&.dig("plan", "name")
  end
end
