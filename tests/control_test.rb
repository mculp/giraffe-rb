# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "timeout"
require "open3"
require_relative "../lib/giraffe/control"
require_relative "support/control_cli_fixture"

class ControlReviewTest < Minitest::Test
  include ControlCliFixture

  def test_artifact_lookup_cannot_override_the_configured_directory
    request = {action: "artifact", id: SecureRandom.uuid, artifact_id: SecureRandom.uuid}
    reject_invalid_lookup(request)
    rejected(/artifact_unavailable/, **request)
    rejected(/artifact_unavailable/, **request.merge(artifact_id: "../outside"))
    refute File.exist?(root)
  end

  private def reject_invalid_lookup(request)
    rejected(/invalid/, **request.merge(path: dir))
    rejected(/invalid/, **request.except(:id))
  end

  def test_review_is_private_and_bound_to_the_ticket_config_and_commit
    plan = review
    assert_redacted_review(plan)
    request = launch(plan: plan)
    assert_review_binding(request)
  end

  private def assert_review_binding(request)
    assert_ticket_binding(request)
    assert_config_binding(request)
    assert_commit_binding(request)
  end

  private def assert_redacted_review(plan)
    assert_equal ticket.slice("id", "title"), plan["ticket"]
    assert_equal 25, plan.dig("project", "run_budget_usd")
    assert_equal git("rev-parse", "HEAD"), plan["base_sha"]
    refute_match(/Private details|#{Regexp.escape(dir)}|script.json|spec_command/, JSON.generate(plan))
  end

  private def assert_ticket_binding(request)
    rejected(/changed/, **request.merge(request_id: SecureRandom.uuid))
    rejected(/changed/, **request.merge(ticket: ticket.merge("description" => "Changed")))
  end

  private def assert_config_binding(request)
    File.write(path, JSON.generate(config.merge("run_budget_usd" => 99)))
    rejected(/changed/, **request)
    File.write(path, JSON.generate(config))
  end

  private def assert_commit_binding(request)
    advance_base
    rejected(/changed/, **request)
    refute File.exist?(root)
  end

  def test_review_shows_effective_backend_and_destination_without_paths
    assert_local_destination

    assert_temper_destination

    assert_sqlite_destination
  end

  private def assert_local_destination
    local_project = review["project"]
    assert_equal "local", local_project["store"]
    assert_equal "local", local_project["backend"]
    assert_equal "This machine", local_project["destination"]
    refute_match(/temper/i, JSON.generate(local_project))
  end

  private def assert_temper_destination
    File.write(path, JSON.generate(config.merge("store" => "mirrored", "context" => "+team/runs")))
    temper_project = review["project"]
    assert_equal "mirrored", temper_project["store"]
    assert_equal "temper", temper_project["backend"]
    assert_equal "+team/runs", temper_project["destination"]
  end

  private def assert_sqlite_destination
    File.write(path, JSON.generate(config.merge(sqlite_destination)))
    sqlite_project = review["project"]
    assert_equal "sqlite", sqlite_project["backend"]
    assert_equal "team.sqlite3", sqlite_project["destination"]
    refute_includes JSON.generate(sqlite_project), dir
  end

  private def sqlite_destination
    {"store" => "mirrored", "backend" => "sqlite", "database" => File.join(dir, "team.sqlite3")}
  end
end

class ControlStartReviewTest < Minitest::Test
  include ControlCliFixture

  def test_review_refuses_mismatched_origin_and_dirty_checkout
    File.write(path, JSON.generate(config.merge("runner" => "claude")))
    rejected(/origin/, action: "review", ticket: ticket)
    reject_dirty_checkout
    assert_clean_checkout_is_reviewable
  end

  private def assert_clean_checkout_is_reviewable
    File.delete(File.join(repo, "changes"))
    assert_equal "claude", review.dig("project", "runner")
    refute File.exist?(root)
  end

  private def reject_dirty_checkout
    git("remote", "set-url", "origin", "git@github.com:example/app.git")
    File.write(File.join(repo, "changes"), "local")
    rejected(/dirty/, action: "review", ticket: ticket)
  end

  def test_review_checks_the_exact_github_ssh_over_443_destination
    File.write(path, JSON.generate(config.merge("runner" => "claude")))
    git("remote", "set-url", "origin", "ssh://git@ssh.github.com:443/example/app.git")
    assert_equal "claude", review.dig("project", "runner")
    reject_wrong_ssh_destinations
  end

  private def reject_wrong_ssh_destinations
    %w[ssh.github.com:443/other/app.git ssh.github.com:44/example/app.git ssh.github.com.invalid:443/example/app.git].each do |target|
      git("remote", "set-url", "origin", "ssh://git@#{target}")
      rejected(/origin/, action: "review", ticket: ticket)
    end
  end

  def test_no_run_without_review_or_with_dry_run_or_sensitive_data
    rejected(/invalid/, **launch.merge(request_id: nil))
    rejected(/changed/, **launch.merge(fingerprint: nil))
    reject_invalid_tickets
    reject_dry_run
  end

  private def reject_invalid_tickets
    rejected(/ticket/, action: "review", ticket: ticket.except("title"))
    rejected(/ticket/, action: "review", ticket: ticket.merge("url" => ["path"]))
    rejected(/ticket/, action: "review", ticket: ticket.merge("description" => "x" * 131_073))
    rejected(/sensitive/, action: "review", ticket: ticket.merge("description" => "lin_api_" + "a" * 35))
  end

  private def reject_dry_run
    File.write(path, JSON.generate(config.merge("dry_run" => true)))
    rejected(/dry_run/, **launch)
    refute File.exist?(root)
  end
end

class ControlLifecycleTest < Minitest::Test
  include ControlCliFixture

  def test_start_then_answer_resume_and_cancel_the_exact_run
    plan, id = launch_idempotently
    ready = assert_answers_enable_resume(id: id, plan: plan)
    later = assert_idempotent_resume(ready: ready, id: id)
    assert_idempotent_cancel(later: later, id: id)
  end

  private def assert_answers_enable_resume(id:, plan:)
    run = assert_started_run(id: id, plan: plan)
    reject_premature_actions(run)
    second = assert_idempotent_answer(run)
    partial = assert_partial_answer(id: id, second: second, run: run)
    ready = answer_remaining_question(partial: partial, second: second, id: id)
  end

  private def launch_idempotently
    plan = review
    request = launch(plan: plan)
    handles = assert_concurrent_receipts(request)
    id = handles.first["run_id"]
    [plan, id]
  end

  private def assert_concurrent_receipts(request)
    handles = 2.times.map { Thread.new { control(**request) } }.map(&:value)
    assert_equal handles[0], handles[1]
    assert_equal %w[request_id run_id status], handles.first.keys.sort
    handles
  end

  private def assert_started_run(id:, plan:)
    run = settled(id)
    assert_equal 1, control(action: "observe")["runs"].length
    assert_equal plan["base_sha"], Giraffe::Run.load(File.join(root, id, "run.jsonl")).config["base"]
    assert_equal %w[answer cancel], run["actions"].sort
    run
  end

  private def reject_premature_actions(run)
    rejected(/unavailable/, **change(run, action: "resume"))
    rejected(/unavailable/, **change(run, action: "sync"))
    rejected(/invalid/, **change(run, action: "publish"))
    rejected(/invalid/, **change(run, action: "answer").merge(answer: "  ", question_id: "missing"))
  end

  private def assert_idempotent_answer(run)
    stale = change(run, action: "cancel")
    first, second = run["questions"]
    assert_answer_receipt(run: run, first: first)
    rejected(/stale revision/, **stale)
    second
  end

  private def assert_answer_receipt(run:, first:)
    reply = change(run, action: "answer").merge(question_id: first.fetch("id"), answer: "--help\nPrivate reply")
    assert_equal control(**reply), control(**reply)
    rejected(/different command/, **reply.merge(answer: "Changed"))
  end

  private def assert_partial_answer(id:, second:, run:)
    partial = control(action: "observe", id: id)["run"]
    assert_equal [second], partial["questions"]
    assert_equal run["cursor"] + 1, partial["cursor"]
    assert_answer_event_is_redacted(partial)
    partial
  end

  private def assert_answer_event_is_redacted(partial)
    assert_equal ["answer"], partial["events"].last(1).map { |event| event["e"] }
    refute_includes JSON.generate(partial), "Private reply"
  end

  private def answer_remaining_question(partial:, second:, id:)
    control(**change(partial, action: "answer"), question_id: second["id"], answer: "On the home page")
    ready = control(action: "observe", id: id)["run"]
    assert_equal %w[cancel resume], ready["actions"].sort
    ready
  end

  private def assert_idempotent_resume(ready:, id:)
    resume = change(ready, action: "resume")
    accepted = control(**resume)
    later = settled(id)
    assert_resumed_question(later: later, accepted: accepted, resume: resume)
    later
  end

  private def assert_resumed_question(later:, accepted:, resume:)
    assert_equal "Which date?", later.dig("questions", 0, "text")
    assert_equal accepted, control(**resume)
  end

  private def assert_idempotent_cancel(later:, id:)
    cancel = change(later, action: "cancel")
    assert_equal control(**cancel), control(**cancel)
    final = control(action: "observe", id: id)["run"]
    assert_cancelled_run(final)
  end

  private def assert_cancelled_run(final)
    assert_empty final["actions"]
    assert_equal "cancelled", final["status"]
    rejected(/unavailable/, **change(final, action: "resume"))
  end
end

class ControlCatalogTest < Minitest::Test
  include ControlCliFixture

  def test_only_runs_matching_the_trusted_config_can_be_controlled
    run = settled(control(**launch)["run_id"])
    reject_invalid_cancel(run)
    assert_foreign_run_is_read_only(run)
  end

  private def reject_invalid_cancel(run)
    rejected(/invalid/, **change(run, action: "cancel").merge(id: "../other"))
    rejected(/invalid/, **change(run, action: "cancel").except(:revision))
  end

  private def assert_foreign_run_is_read_only(run)
    File.write(path, JSON.generate(config.merge("github_repo" => "another/app")))
    observed = control(action: "observe", id: run["run_id"])["run"]
    assert_empty observed["actions"]
    rejected(/project/, **change(run, action: "cancel"))
    refute File.exist?(File.join(root, run["run_id"], "cancel.request"))
  end

  def test_controls_survive_additions_to_the_catalog_but_never_a_replacement_or_removal
    assert_catalog_changes
    assert_tool_changes
  end

  private def assert_catalog_changes
    catalog = {"workflow_checks" => {"Pinned" => ["true"]}, "workflow_models" => ["sonnet"]}
    row = launch_with_catalog(catalog)
    changed = {"workflow_checks" => {"Pinned" => ["true"], "New" => ["false"]}, "workflow_models" => %w[haiku sonnet]}
    assert_catalog_actions(row, changed: changed)
  end

  private def assert_catalog_actions(row, changed:)
    assert_includes actions_for(row, options: changed), "answer"
    assert_empty actions_for(row, options: changed.merge("workflow_checks" => {"Pinned" => ["false"]}))
    assert_empty actions_for(row, options: changed.merge("workflow_models" => ["haiku"]))
    assert_empty actions_for(row, options: changed.merge("checks" => [["false"]]))
    assert_includes actions_for(row, options: changed), "cancel"
  end

  private def launch_with_catalog(options)
    File.write(path, JSON.generate(config.merge(options)))
    settled(control(**launch)["run_id"])
  end

  private def actions_for(row, options:)
    File.write(path, JSON.generate(config.merge(options)))
    control(action: "observe", id: row["run_id"])["run"]["actions"]
  end

  private def assert_tool_changes
    pinned = {"workflow_tools" => {"Sel" => catalog_tool}}
    row = launch_with_catalog(pinned)
    assert_tool_actions(row)
    File.write(path, JSON.generate(config.merge(pinned)))
    assert_equal "accepted", control(**change(row, action: "cancel"))["status"]
  end

  private def catalog_tool
    {"version" => "1", "argv" => ["sel"], "inputs" => [], "outputs" => ["tests"],
     "capabilities" => {"network" => false, "writes" => false},
     "limits" => {"timeout_seconds" => 5, "max_output_bytes" => 100}}
  end

  private def assert_tool_actions(row)
    tool = catalog_tool
    assert_includes tool_actions(row, tools: {"Sel" => tool, "Other" => tool}), "cancel"
    assert_empty tool_actions(row, tools: {"Sel" => tool.merge("version" => "2")})
    assert_empty tool_actions(row, tools: {"Sel" => tool.merge("argv" => ["other"])})
    assert_empty tool_actions(row, tools: {})
  end

  private def tool_actions(row, tools:)
    actions_for(row, options: {"workflow_tools" => tools})
  end
end

class ControlRunSafetyTest < Minitest::Test
  include ControlCliFixture

  def test_an_active_writer_only_accepts_a_cancellation_request
    row, id, run = load_waiting_run
    run.lock { assert_active_writer_actions(row, id: id, run: run) }
  end

  private def assert_active_writer_actions(row, id:, run:)
    assert_equal ["cancel"], control(action: "observe", id: id)["run"]["actions"]
    rejected(/unavailable/, **change(row, action: "answer"), question_id: row["questions"][0]["id"], answer: "No")
    assert_equal "accepted", control(**change(row, action: "cancel"))["status"]
    assert run.cancel_requested?
    assert_empty control(action: "observe", id: id)["run"]["actions"]
  end

  private def load_waiting_run
    row = settled(control(**launch)["run_id"])
    id = row.fetch("run_id")
    run = Giraffe::Run.load(File.join(root, id, "run.jsonl"))
    [row, id, run]
  end

  def test_run_commands_never_write_through_links_or_wait_on_a_pipe
    row = settled(control(**launch)["run_id"])
    run_dir = File.join(root, row["run_id"])
    outside = create_outside_directory
    reject_external_links(row, run_dir: run_dir, outside: outside)
    reject_fifo_lock(dir: run_dir, row: row)
  end

  private def reject_external_links(row, run_dir:, outside:)
    reject_request_directory_link(outside: outside, dir: run_dir, row: row)
    reject_cancellation_file_link(outside: outside, dir: run_dir, row: row)
  end

  private def create_outside_directory
    outside = File.join(self.dir, "outside")
    Dir.mkdir(outside)
    outside
  end

  private def reject_request_directory_link(outside:, dir:, row:)
    File.symlink(outside, File.join(dir, ".requests"))
    rejected(/unsafe request directory/, **change(row, action: "cancel"))
    assert_empty Dir.children(outside)
    File.unlink(File.join(dir, ".requests"))
  end

  private def reject_cancellation_file_link(outside:, dir:, row:)
    target = File.join(outside, "file")
    link = File.join(dir, "cancel.request")
    reject_linked_marker(target: target, link: link, row: row)
  end

  private def reject_linked_marker(target:, link:, row:)
    File.symlink(target, link)
    rejected(/unsafe run file/, **change(row, action: "cancel"))
    refute File.exist?(target)
    File.unlink(link)
  end

  private def reject_fifo_lock(dir:, row:)
    lock = File.join(dir, "harness.lock")
    File.unlink(lock)
    File.mkfifo(lock, 0o600)
    rejected(/unsafe run file/, action: "observe", id: row["run_id"])
  end
end

class ControlMirrorTest < Minitest::Test
  include ControlCliFixture

  def test_mirrored_runs_can_sync_but_an_unsubstantiated_draft_cannot_be_propagated
    id, row = start_mirrored_run
    assert_mirror_sync(row)
    draft = unsubstantiated_draft(id)
    assert_unconfirmed_draft(draft)
  end

  private def assert_mirror_sync(row)
    assert_includes row["actions"], "sync"
    assert_equal "accepted", control(**change(row, action: "sync"))["status"]
  end

  private def unsubstantiated_draft(id)
    run = Giraffe::Run.load(File.join(root, id, "run.jsonl"))
    run.update(status: "draft_pr", questions: [])
    draft = control(action: "observe", id: id)["run"]
  end

  private def assert_unconfirmed_draft(draft)
    assert_equal "unconfirmed", draft["status"]
    assert_empty draft["actions"]
    rejected(/unavailable/, **change(draft, action: "sync"))
    rejected(/unavailable/, **change(draft, action: "cancel"))
  end

  def test_restored_read_only_run_advertises_no_mutating_actions_and_refuses_commands
    id, row = start_mirrored_run
    assert_mutating_actions(row)

    observed = inspect_restored_run(id)
    reject_read_only_commands(observed)
  end

  private def inspect_restored_run(id)
    mark_run_read_only(id)
    observed = assert_inspection(id)
  end

  private def assert_mutating_actions(row)
    assert_includes row["actions"], "sync"
    assert_includes row["actions"], "cancel"
  end

  private def mark_run_read_only(id)
    run_path = File.join(root, id, "run.jsonl")
    File.write(Giraffe::LocalStore.sibling(run_path, ".inspected.json"), JSON.generate("read_only" => true))
  end

  private def assert_inspection(id)
    observed = control(action: "observe", id: id)["run"]
    assert_equal true, observed.dig("inspection", "read_only")
    assert_empty observed["actions"]
    observed
  end

  private def reject_read_only_commands(observed)
    %w[sync cancel resume].each do |action|
      rejected(/unavailable/, **change(observed, action: action))
    end
  end
end
