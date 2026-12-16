# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "rbconfig"
require "open3"
require_relative "../lib/giraffe/harness"
require_relative "../lib/giraffe/controller"
require_relative "../lib/giraffe/control"
require_relative "../lib/giraffe/observer"
require_relative "../lib/giraffe/graph_view"

# Live insertion of a Human Approval gate before PUBLISH, driven through the
# controller, the journal, the observer and the real harness. Unit-level validation
# lives in workflows_edit_test.rb; this file proves the behaviour end to end.
class WorkflowsLiveGateTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  GATE = "w-human-approval-before-publish"
  Invalid = Giraffe::Workflows::Invalid
  Conflict = Giraffe::Workflows::Conflict

  class FakeGitHub
    attr_reader :calls
    def initialize = @calls = []

    def publish(**args)
      @calls << args
      sha = Giraffe::Git.new.head(args.fetch(:worktree))
      {"schema_version" => 1, "action" => "created", "observed_at" => "2026-10-31T12:00:00Z",
       "repository" => {"id" => "repo-1", "name_with_owner" => "example/app"},
       "pull_request" => {"id" => "pr-1", "number" => 12, "url" => "https://github.com/example/app/pull/12",
                          "base_ref" => args[:base], "head_ref" => args[:head], "head_sha" => sha,
                          "is_draft" => true, "state" => "open", "updated_at" => "2026-10-31T12:00:00Z"}}
    end
  end

  def setup
    @tmp = Dir.mktmpdir("giraffe-live-gate-")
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
    @old_env = ENV.to_h
    ENV["FAKE_TEMPER_CONTEXT"] = File.join(@tmp, "temper.json")
    ENV["FAKE_TEMPER_LOG"] = File.join(@tmp, "temper.log")
    ENV["PR_GRAPH_TEMPER_BIN"] = File.join(ROOT, "evals/fixtures/fake_temper.rb")
    File.write(ENV["FAKE_TEMPER_CONTEXT"], JSON.generate("context" => "+test/runs", "rows" => [], "contents" => {}, "artifacts" => [], "shapes" => {}))
    @github = FakeGitHub.new
  end

  def teardown
    return unless @tmp

    ENV.replace(@old_env)
    FileUtils.remove_entry(@tmp)
  end

  def config(**overrides)
    overrides = overrides.transform_keys(&:to_s)
    workflow = {"finish" => "PUBLISH"}.merge(overrides.delete("workflow") || {})
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => @repo, "runs_dir" => File.join(@tmp, "runs"),
      "github_repo" => "example/app", "base" => "origin/main", "sandbox_checks" => false,
      "checks" => [[RbConfig.ruby, "-e", "abort 'wrong greeting' unless File.read('app.rb').include?('fixed')"]],
      "spec_command" => [RbConfig.ruby, "{spec}"], "runner" => "scripted", "context" => "+test/runs",
      "workflow" => workflow
    ).merge(overrides).compact)
  end

  def ticket = {"id" => "DEMO-1", "title" => "Show the requested greeting", "description" => "Show fixed and preserve existing inputs."}
  def clauses = %w[outcome:greeting constraint:input]

  def script
    {"triage" => [{"questions" => [], "summary" => "A requested greeting change", "ui" => false, "bug" => false, "outcome_register" => {
       "why" => "People need the requested greeting.", "actors" => [{"id" => "actor:user", "situation" => "A person reading a greeting."}],
       "positive_postconditions" => [{"id" => clauses[0], "statement" => "People see the requested greeting."}],
       "negative_face" => [{"id" => clauses[1], "statement" => "Existing input remains readable."}], "declared_gaps" => []}}],
     "investigate" => Array.new(3) { {"questions" => [], "summary" => "Greeting is in app.rb", "findings" => []} },
     "plan" => [{"questions" => [], "ui" => false,
                 "implementation_plan" => {"steps" => [{"id" => "greeting", "classification" => "CONFORM", "intent" => "Change greeting and preserve input behavior",
                                                        "outcome_ids" => clauses, "evidence" => [{"role" => "existing_pattern", "kind" => "codebase", "ref" => "app.rb:1", "claim" => "Greeting is emitted here"}]}]},
                 "test_plan" => {"coverage" => clauses.map { |id| {"outcome_id" => id, "status" => "planned", "planned_node" => "VERIFY", "strategy" => "Execute the greeting check"} }}}],
     "build" => [{"output" => {"questions" => [], "summary" => "Updated greeting"}, "writes" => {"app.rb" => "puts 'fixed'\n"}}],
     "review" => [{"questions" => [], "summary" => "No blocking findings", "findings" => []}],
     "audit" => [{"questions" => [], "clauses" => clauses.map { |id| {"clause_id" => id, "verdict" => "met", "evidence" => [{"ref" => "app.rb:1", "note" => "Executed checks pass"}]} }, "missed" => [], "screens" => []}],
     "pr_body" => [{"questions" => [], "title" => "Show requested greeting", "body" => "## Description\nChanges greeting.\n\n## Notes\nExecutable checks passed."}]}
  end

  def execute(run, data = script)
    runner = Giraffe::Runners::Scripted.new(data)
    Giraffe::Harness.new(run, runner: runner, github: @github).run
  end

  # A run whose Build and Verify are done and which then waits on an ordinary
  # question placed before Publish. Publish has not been admitted. No gate exists.
  def waiting_run(**overrides)
    nodes = [{"id" => "w-question", "kind" => "question", "name" => "Question", "before" => "PUBLISH",
              "after" => [], "prompt" => "Anything to add?"}]
    workflow = {"nodes" => nodes}.merge(overrides.delete(:workflow) || {})
    run = Giraffe::Run.start(config(workflow: workflow, **overrides), ticket: ticket)
    execute(run)
    run
  end

  def reload(run) = Giraffe::Run.load(run.path)
  def journal_path(run) = run.path.delete_suffix(".jsonl") + ".state.jsonl"
  def journal(run) = File.binread(journal_path(run))
  def controller(id = nil, **opts) = Giraffe::Controller.new({actor: "operator", request_id: id}.merge(opts))
  def edit(run, command, args, id = nil, **opts) = controller(id, **opts).change(run, command: command, args: args)
  def worktree(run) = File.join(run.directory, "worktree")
  def attempts(run, *nodes) = run.coordinator.snapshot["attempts"].select { |_, a| nodes.include?(a["node"]) }
  def publish_attempts(run) = attempts(run, "PUBLISH")
  def progress(run) = run.state.dig("runtime", "workflow_progress", GATE)
  def gated?(run) = run.workflow["nodes"].any? { |n| n["id"] == GATE }

  def answer_question(run)
    question = run.state["questions"].find { |q| q["kind"] != "approval" }
    run.answer(question["id"], text: "No")
  end

  # Gate in place, the other question answered, and the harness parked on the gate.
  def gated_waiting_run(**overrides)
    run = waiting_run(**overrides)
    edit(run, "confirm_edit", %w[approval PUBLISH], "gate-1")
    run = reload(run)
    answer_question(run)
    execute(run)
    reload(run)
  end

  def approval_question(run) = run.state["questions"].find { |q| q["kind"] == "approval" }

  # ---- catalog, proposals and routes ----

  def test_catalog_lists_every_type_with_requirements_and_a_reason_when_unavailable
    run = waiting_run
    result = edit(run, "catalog_nodes", [])
    assert_equal "catalog", result["status"]
    entries = result["nodes"].to_h { |e| [e["kind"], e] }
    assert_equal %w[approval question review check], entries.keys
    assert entries["approval"]["available"]
    assert entries["approval"]["executable"]
    assert_equal ["prompt"], entries["approval"]["requires"]
    %w[question review check].each do |kind|
      refute entries[kind]["available"], kind
      assert_kind_of String, entries[kind]["reason"]
      refute_empty entries[kind]["reason"]
    end
    edit(run, "confirm_edit", %w[approval PUBLISH], "gate-1")
    entries = edit(reload(run), "catalog_nodes", []).fetch("nodes").to_h { |e| [e["kind"], e] }
    refute entries["approval"]["available"]
    assert_match(/already sits/, entries["approval"]["reason"])
  end

  def test_read_only_catalog_and_propose_write_no_request_receipts
    run = waiting_run
    requests_dir = File.join(run.directory, ".requests")
    refute File.exist?(requests_dir)
    edit(run, "catalog_nodes", [], "same-req-1")
    edit(run, "propose_edit", %w[approval PUBLISH], "same-req-1")
    refute File.exist?(requests_dir), "read-only catalog_nodes and propose_edit must never write .requests/"
    # Even reusing the same request_id for confirm_edit cannot collide with propose_edit.
    accepted = edit(reload(run), "confirm_edit", %w[approval PUBLISH], "same-req-1", expected_revision: 1)
    assert_equal "accepted", accepted["status"]
    assert accepted["enforced"]
  end

  def test_manual_and_natural_language_routes_make_the_same_proposal_without_writing
    run = waiting_run
    before = journal(run)
    manual = edit(run, "propose_edit", %w[approval PUBLISH], "m1")
    text = edit(run, "propose_edit", ["text", "Add a Human Approval gate before Publish"], "t1")
    assert_equal manual.except("request_id"), text.except("request_id")
    assert_equal "proposed", manual["status"]
    refute manual["enforced"]
    assert manual["display_path"].end_with?("Human Approval → Publish")
    assert_equal before, journal(run)
    refute gated?(reload(run))
  end

  def test_manual_and_natural_language_routes_make_the_same_refusal_and_leave_the_journal_alone
    run = waiting_run
    before = journal(run)
    requests = {"manual" => %w[approval VERIFY], "text" => ["text", "Add a Human Approval gate before Verify"]}
    messages = requests.map do |_, args|
      %w[propose_edit confirm_edit].map do |command|
        error = assert_raises(Invalid) { edit(run, command, args, command == "confirm_edit" ? "refuse-#{args.first}" : nil) }
        error.message
      end
    end.flatten
    assert_equal 1, messages.uniq.size
    assert_match(/too late|already started/, messages.first)
    assert_equal before, journal(run)
    assert_raises(Invalid) { edit(run, "propose_edit", ["text", "Remove the gate"]) }
    assert_raises(Invalid) { edit(run, "confirm_edit", %w[question PUBLISH], "refuse-question") }
    assert_equal before, journal(run)
  end

  # ---- confirmation, revisions and replay ----

  def test_confirmation_appends_one_linked_revision_and_replays_what_was_in_force_at_each_step
    run = waiting_run
    before = journal(run)
    base_rows = run.store.read_states
    base = base_rows.last.dig("config", "workflow_snapshot")
    result = edit(run, "confirm_edit", %w[approval PUBLISH], "gate-1")
    assert_equal "accepted", result["status"]
    assert result["enforced"]
    assert_equal "gate-1", result["request_id"]
    after = journal(run)
    assert after.start_with?(before), "the journal is append-only"
    rows = reload(run).store.read_states
    assert_equal base_rows.size + 1, rows.size
    index = rows.index { |r| r["workflow_revision"] }
    assert_equal rows.size - 1, index
    marker = rows[index]["workflow_revision"]
    assert_equal "operator", marker["actor"]
    assert_equal "gate-1", marker["request_id"]
    assert_equal run.id, marker["run_id"]
    assert_equal({"before" => "PUBLISH", "node_id" => GATE}, marker["insertion_point"])
    assert_equal marker["id"] - 1, marker["parent_revision_id"]
    rows.each_index do |i|
      plan = Giraffe::RunState.workflow_at(rows, position: i)
      if i < index
        assert_equal base, plan, "row #{i} predates the gate"
      else
        assert_includes plan["steps"], GATE, "row #{i} is governed by the gate"
      end
    end
    assert_equal rows.last["config"]["workflow_snapshot"], Giraffe::RunState.latest(rows)["config"]["workflow_snapshot"]
  end

  def test_a_tampered_revision_chain_is_refused_on_load
    run = waiting_run
    edit(run, "confirm_edit", %w[approval PUBLISH], "gate-1")
    lines = journal(run).lines
    row = JSON.parse(lines.last)
    row["workflow_revision"]["parent_revision_id"] = 99
    File.binwrite(journal_path(run), (lines[0...-1] + [JSON.generate(row) + "\n"]).join)
    assert_raises(Giraffe::Error) { Giraffe::Run.load(run.path) }
  end

  def test_retrying_the_same_request_adds_no_second_gate
    run = waiting_run
    first = edit(run, "confirm_edit", %w[approval PUBLISH], "gate-1")
    after = journal(run)
    again = edit(reload(run), "confirm_edit", %w[approval PUBLISH], "gate-1")
    assert again["replayed"]
    assert again["enforced"], "a retried confirmation must still be shown as enforced"
    assert_equal first.values_at("request_id", "revision", "path"), again.values_at("request_id", "revision", "path")
    assert_equal after, journal(run)
    assert_equal 1, reload(run).workflow["nodes"].count { |n| n["id"] == GATE }
    assert_raises(Giraffe::Error) { edit(reload(run), "confirm_edit", %w[approval VERIFY], "gate-1") }
    assert_equal after, journal(run)
  end

  def test_concurrent_confirmations_leave_exactly_one_gate
    run = waiting_run
    outcomes = 4.times.map do |i|
      Thread.new { edit(Giraffe::Run.load(run.path), "confirm_edit", %w[approval PUBLISH], "race-#{i}") rescue $! }
    end.map(&:value)
    assert_equal 1, outcomes.count { |o| o.is_a?(Hash) }, outcomes.inspect
    assert(outcomes.reject { |o| o.is_a?(Hash) }.all? { |e| e.is_a?(Invalid) || e.is_a?(Conflict) })
    rows = reload(run).store.read_states
    assert_equal 1, rows.count { |r| r["workflow_revision"] }
    assert_equal 1, reload(run).workflow["nodes"].count { |n| n["kind"] == "approval" }
  end

  # Control::RunCommands ignores the journal revision on edits (which the harness
  # advances on every save) while enforcing optimistic concurrency on expected_revision.
  def test_control_forwards_expected_revision_and_ignores_stale_journal_revision
    run = waiting_run
    observed = Giraffe::Observer.new(File.join(@tmp, "runs")).read(run.id).fetch("run")
    assert_equal 1, observed["workflow_revision_id"]
    commands = Giraffe::Control::RunCommands.new(config)
    stale_journal = run.state["revision"] - 1
    req = SecureRandom.uuid
    stale_wf = assert_raises(Conflict) do
      commands.change({"action" => "confirm_edit", "id" => run.id, "revision" => stale_journal, "request_id" => SecureRandom.uuid,
                       "node_type" => "approval", "before" => "PUBLISH", "expected_revision" => 9})
    end
    assert_equal Giraffe::Workflows::Catalog::STALE, stale_wf.message
    refute gated?(reload(run))
    result = commands.change({"action" => "confirm_edit", "id" => run.id, "revision" => stale_journal, "request_id" => req,
                              "node_type" => "approval", "before" => "PUBLISH", "expected_revision" => 1})
    assert result["enforced"]
    assert_equal 2, result["revision"]
    again = commands.change({"action" => "confirm_edit", "id" => run.id, "revision" => stale_journal + 3, "request_id" => req,
                             "node_type" => "approval", "before" => "PUBLISH", "expected_revision" => 1})
    assert again["enforced"] && again["replayed"]
    assert_equal 2, Giraffe::Observer.new(File.join(@tmp, "runs")).read(run.id).dig("run", "workflow_revision_id")
    assert_equal 1, reload(run).workflow["nodes"].count { |n| n["id"] == GATE }
  end

  def test_a_retried_proposal_is_still_a_proposal_and_never_enforced
    run = waiting_run
    first = edit(run, "propose_edit", %w[approval PUBLISH], "look-1")
    again = edit(reload(run), "propose_edit", %w[approval PUBLISH], "look-1")
    assert_equal "proposed", again["status"]
    refute again["enforced"]
    assert_equal first["path"], again["path"]
    refute gated?(reload(run))
  end

  # ---- isolation ----

  def test_the_edit_leaves_the_template_other_runs_and_completed_evidence_alone
    run = waiting_run
    other = waiting_run
    template = Giraffe::Workflows::Library.new(config).resolve
    other_journal = journal(other)
    done = attempts(run, "BUILD", "VERIFY")
    refute_empty done
    artifacts = run.coordinator.snapshot["artifacts"].select { |a| a["family"] == "verification" }
    refute_empty artifacts
    edit(run, "confirm_edit", %w[approval PUBLISH], "gate-1")
    run = reload(run)
    assert gated?(run)
    assert_equal template, Giraffe::Workflows::Library.new(config).resolve
    assert_equal other_journal, journal(other)
    refute gated?(reload(other))
    assert_equal done, attempts(run, "BUILD", "VERIFY")
    assert_equal artifacts, run.coordinator.snapshot["artifacts"].select { |a| a["family"] == "verification" }
    assert(artifacts.all? { |a| a["status"] == "current" })
  end

  def test_both_routes_commit_the_same_workflow
    manual = waiting_run
    text = waiting_run
    a = edit(manual, "confirm_edit", %w[approval PUBLISH], "gate-m")
    b = edit(text, "confirm_edit", ["text", "Add a Human Approval gate before Publish"], "gate-t")
    assert_equal a.except("request_id"), b.except("request_id")
    assert_equal reload(manual).workflow, reload(text).workflow
  end

  # ---- enforcement & mid-run active harness ----

  def test_mid_run_insertion_while_harness_is_active_parks_cleanly_before_publish
    run = Giraffe::Run.start(config(workflow: {"finish" => "DONE"}), ticket: ticket)
    inserted = false
    runner = Giraffe::Runners::Scripted.new(script)
    run_path = run.path
    original_call = runner.method(:call)
    runner.define_singleton_method(:call) do |request|
      response = original_call.call(request)
      if request.step == "audit" && !inserted
        inserted = true
        Giraffe::Controller.new(actor: "alex", request_id: "mid-run-gate", expected_revision: 1)
                           .change(Giraffe::Run.load(run_path), command: "confirm_edit", args: %w[approval PUBLISH])
      end
      response
    end
    Giraffe::Harness.new(run, runner: runner, github: @github).run
    parked = reload(run)
    assert inserted
    assert_equal "waiting_for_answers", parked.state["status"]
    assert_nil parked.state["error"]
    assert_empty publish_attempts(parked)
    assert_empty @github.calls
    assert_equal "DONE", parked.workflow["steps"].last
    # Observer exposes candidate_sha, diff_summary, verification_sha256, and workflow_revision_id.
    observed = Giraffe::Observer.new(File.join(@tmp, "runs")).read(parked.id).fetch("run")
    assert_equal 2, observed["workflow_revision_id"]
    question = observed["questions"].first
    assert_equal "approval", question["kind"]
    assert_equal @git.head(worktree(parked)), question["candidate_sha"]
    assert_match(/1 file changed/, question["diff_summary"])
    assert_match(/\A[0-9a-f]{64}\z/, question["verification_sha256"])
  end

  def test_the_gate_stops_publication_until_an_explicit_approval_and_survives_restarts
    run = gated_waiting_run
    assert_equal "waiting_for_answers", run.state["status"]
    question = approval_question(run)
    assert question, "the gate must ask for a decision"
    assert_equal GATE, question["node_id"]
    assert_equal @git.head(worktree(run)), question["candidate_sha"]
    assert_match(/1 file changed/, question["diff_summary"])
    assert_match(/\A[0-9a-f]{64}\z/, question["verification_sha256"])
    assert_empty publish_attempts(run)
    assert_empty @github.calls
    assert_raises(PrGraph::Coordinator::CoordinatorError) { run.coordinator.start("PUBLISH", worktree: worktree(run)) }

    # Restart before approval: still blocked, still the same question.
    restarted = reload(run)
    assert_equal question["id"], approval_question(restarted)["id"]
    execute(restarted, {})
    assert_empty @github.calls
    assert_empty publish_attempts(restarted)

    # Comments, answers, model output and ordinary resume cannot approve.
    assert_raises(Giraffe::Error) { reload(run).answer(question["id"], text: "Approved, go ahead") }
    execute(reload(run), script)
    assert_empty @github.calls
    refute progress(reload(run)).to_h.key?("approved_at")

    edit(reload(run), "approve", [question["id"]], "approve-1")
    approved = reload(run)
    assert_equal %w[Approved operator approve-1], progress(approved).values_at("result", "actor", "request_id")
    assert progress(approved)["approved_at"]
    assert_empty @github.calls

    # Restart after approval: the decision is preserved and publication proceeds once.
    execute(reload(run), script)
    assert_equal "draft_pr", reload(run).state["status"]
    assert_equal 1, @github.calls.size
    assert_equal 1, publish_attempts(reload(run)).size
  end

  def test_a_changed_candidate_cannot_be_approved
    run = gated_waiting_run
    question = approval_question(run)
    File.write(File.join(worktree(run), "not-approved"), "unreviewed")
    assert_raises(Giraffe::Error) { edit(run, "approve", [question["id"]], "approve-1") }
    refute progress(reload(run)).to_h.key?("approved_at")
    execute(reload(run), {})
    assert_empty @github.calls
    assert_empty publish_attempts(reload(run))
  end

  def test_requesting_changes_records_the_decision_and_keeps_publication_blocked
    run = gated_waiting_run
    question = approval_question(run)
    result = edit(run, "request_changes", [question["id"], "Reword", "the", "greeting"], "changes-1")
    assert_equal "changes_requested", result["status"]
    assert result["publication_blocked"]
    run = reload(run)
    row = progress(run)
    assert_equal %w[ChangesRequested operator changes-1], row.values_at("result", "actor", "request_id")
    assert_equal "Reword the greeting", row["note"]
    refute row.key?("approved_at")
    assert_equal "paused", run.state["status"]
    # Observer projection preserves changes_requested status, actor, and note (not Paused).
    observed = Giraffe::Observer.new(File.join(@tmp, "runs")).read(run.id).fetch("run")
    gate_node = observed["nodes"].find { |n| n["id"] == GATE }
    assert_equal "changes_requested", gate_node["status"]
    assert_equal %w[changes_requested ChangesRequested operator Reword\ the\ greeting],
                 gate_node["attempts"].last.values_at("state", "result", "actor", "note")
    # Resuming without a fresh repair/verification must not reopen approval on the declined candidate.
    err = assert_raises(Invalid) { execute(reload(run), script) }
    assert_match(/Repair and re-verify/, err.message)
    refreshed = reload(run)
    assert_equal "paused", refreshed.state["status"]
    assert_empty refreshed.state["questions"]
    assert_equal 1, progress(refreshed)["iteration"]
    assert_raises(PrGraph::Coordinator::CoordinatorError) { refreshed.coordinator.start("PUBLISH", worktree: worktree(refreshed)) }
    assert_empty publish_attempts(refreshed)
    assert_empty @github.calls
  end

  def test_catalog_nodes_via_control_honors_standalone_before_stage
    run = waiting_run
    commands = Giraffe::Control::RunCommands.new(config)
    result = commands.change({"action" => "catalog_nodes", "id" => run.id, "revision" => run.state["revision"],
                              "request_id" => SecureRandom.uuid, "before" => "VERIFY"})
    assert_equal "catalog", result["status"]
    approval = result["nodes"].find { |n| n["kind"] == "approval" }
    refute approval["available"], "VERIFY already ran, so standalone before: VERIFY must report unavailable"
    assert_match(/Verify.*too late/i, approval["reason"])
  end

  def test_temper_and_sqlite_sync_and_restore_preserve_live_gate_read_only
    db = File.join(@tmp, "mirror.sqlite")
    [
      [{store: "mirrored", backend: "temper"}, {context: "+test/runs"}, "restored-temper"],
      [{store: "mirrored", backend: "sqlite", database: db, context: nil}, {database: db}, "restored-sqlite"]
    ].each do |mirror, where, folder|
      run = waiting_run(**mirror)
      edit(run, "confirm_edit", %w[approval PUBLISH], "gate-sync-#{folder}", expected_revision: 1)
      run = reload(run)
      sync = run.sync
      assert sync["synced"], "#{folder} sync failed: #{sync.inspect}"
      runs_root = File.join(@tmp, folder)
      dest = File.join(runs_root, run.id)
      restored_path, restored_state = Giraffe::Run.restore(run.id, where: where, ticket: ticket["id"], destination: dest)
      assert_equal 2, restored_state.dig("workflow_revision", "id")
      restored = Giraffe::Run.load(restored_path)
      assert Giraffe::Run.inspected?(restored_path)
      assert gated?(restored)
      assert_equal 2, restored.workflow_revision_id
      observed = Giraffe::Observer.new(runs_root).read(run.id).fetch("run")
      assert_equal 2, observed["workflow_revision_id"]
      assert_equal true, observed.dig("inspection", "read_only")
      assert observed["nodes"].any? { |n| n["id"] == GATE && n["kind"] == "approval" }
      assert_raises(Giraffe::Error) { edit(restored, "confirm_edit", %w[approval PUBLISH], "blocked-#{folder}") }
    end
  end

  def test_live_edit_during_sync_does_not_corrupt_earlier_checkpoint
    run = waiting_run(store: "mirrored", backend: "temper")
    earlier = run.state
    edit(run, "confirm_edit", %w[approval PUBLISH], "gate-during-sync", expected_revision: 1)
    assert_operator reload(run).state["revision"], :>, earlier["revision"]
    # Syncing the state captured before the edit must pair it with its own revision prefix, never the newer gate.
    sync = run.store.sync(earlier)
    assert sync["synced"], "sync failed: #{sync.inspect}"
    dest = File.join(@tmp, "restored-earlier")
    restored_path, = Giraffe::Run.restore(run.id, where: {context: "+test/runs"}, ticket: ticket["id"], destination: dest)
    restored = Giraffe::Run.load(restored_path)
    assert_equal earlier["revision"], restored.state["revision"]
    assert_equal 1, restored.workflow_revision_id
    refute gated?(restored)
  end

  # ---- invalid transitions and the race with Publish ----

  def test_an_edit_after_publication_is_refused_and_changes_nothing
    run = Giraffe::Run.start(config, ticket: ticket)
    execute(run)
    assert_equal "draft_pr", run.state["status"]
    before = journal(run)
    assert_raises(Invalid) { edit(reload(run), "confirm_edit", %w[approval PUBLISH], "late-1") }
    assert_equal before, journal(run)
  end

  def test_an_edit_is_too_late_once_a_publish_attempt_is_open
    data = script
    data.delete("pr_body")
    run = Giraffe::Run.start(config, ticket: ticket)
    begin
      execute(run, data)
    rescue StandardError
      nil
    end
    run = reload(run)
    refute_empty publish_attempts(run), "Publish was admitted before it stopped"
    before = journal(run)
    error = assert_raises(Invalid) { edit(run, "confirm_edit", %w[approval PUBLISH], "late-1") }
    assert_match(/too late/, error.message)
    assert_equal before, journal(run)
    refute gated?(reload(run))
  end

  def test_the_edit_succeeds_while_the_harness_owns_the_run_lock
    run = waiting_run
    answer_question(run)
    held = Queue.new
    release = Queue.new
    holder = Thread.new { reload(run).lock { held << true; release.pop } }
    held.pop
    begin
      assert_raises(Giraffe::RunLocked) { reload(run).lock { flunk } }
      result = edit(reload(run), "confirm_edit", %w[approval PUBLISH], "gate-1")
      assert_equal "accepted", result["status"]
    ensure
      release << true
      holder.join
    end
    assert gated?(reload(run))
  end

  # The gate is confirmed while the harness is already admitting nodes. Either the
  # gate is accepted and Publish is refused until approval, or Publish was admitted
  # first and the edit is told it is too late. Never both, never neither.
  def test_confirmation_racing_the_harness_either_gates_publish_or_is_too_late
    3.times do |n|
      run = waiting_run
      answer_question(run)
      starter = Thread.new do
        Giraffe::Harness.new(Giraffe::Run.load(run.path), runner: Giraffe::Runners::Scripted.new(script), github: @github).run
      rescue StandardError => e
        e
      end
      editor = Thread.new do
        edit(Giraffe::Run.load(run.path), "confirm_edit", %w[approval PUBLISH], "race-#{n}")
      rescue StandardError => e
        e
      end
      outcome = editor.value
      starter.value
      run = reload(run)
      if outcome.is_a?(Hash)
        assert_equal "accepted", outcome["status"]
        assert gated?(run), "an accepted gate is in force"
        assert_empty publish_attempts(run), "Publish cannot have been admitted without approval"
        assert_empty @github.calls
        assert_raises(PrGraph::Coordinator::CoordinatorError) { run.coordinator.start("PUBLISH", worktree: worktree(run)) }
      else
        assert_kind_of Invalid, outcome
        assert_match(/too late/, outcome.message)
        refute gated?(run)
        refute_empty publish_attempts(run), "the edit may only lose to an admitted Publish"
        assert_equal 0, run.store.read_states.count { |r| r["workflow_revision"] }, "a refused edit appends nothing"
      end
      @github.calls.clear
    end
  end
end
