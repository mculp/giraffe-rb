# frozen_string_literal: true

require "minitest/autorun"
require "timeout"
require "tmpdir"
require "fileutils"
require "rbconfig"
require "socket"
require "etc"
require "open3"
require_relative "../lib/giraffe/harness"
require_relative "../lib/giraffe/graph_view"
require_relative "../lib/giraffe/observer"
require_relative "../lib/giraffe/resume_recovery"
require_relative "../lib/giraffe/controller"
require_relative "fixtures/screens/fit_check"

# A Temper retry that reaches the real `sleep` fails the test instead of waiting [1, 5, 25] seconds: a test that retries
# injects `sleeper:` and asserts the delays it recorded.
module NoRealTemperSleep
  private

  def sleep(delay) = raise("a real Temper retry sleep of #{delay}s ran in a test; inject sleeper:")
end
Giraffe::Backends::Temper.prepend(NoRealTemperSleep)

class HarnessTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)

  # tests/harness_test.sh runs several processes, each with GIRAFFE_TEST_SHARD=<index>/<count>; unset runs every test.
  def self.shard_methods(methods, spec = ENV.fetch("GIRAFFE_TEST_SHARD", "0/1"))
    match = /\A(\d+)\/(\d+)\z/.match(spec.to_s)
    raise ArgumentError, "invalid GIRAFFE_TEST_SHARD=#{spec.inspect}; expected <index>/<count> with 0 <= index < count" unless match

    index, count = match.captures.map(&:to_i)
    raise ArgumentError, "invalid GIRAFFE_TEST_SHARD=#{spec.inspect}; expected 0 <= index < count" unless count.positive? && index < count

    return methods if count == 1

    positions = methods.sort.each_with_index.to_h
    methods.select { |name| positions.fetch(name) % count == index }
  end

  def self.runnable_methods
    shard_methods(super)
  end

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

  # Passes or fails each run in its queue, and remembers which checkout each ran in.
  class ScriptedChecks
    attr_reader :runs
    def initialize(*exits) = (@exits, @runs = exits, [])
    def run(tree, commands:, **_)
      @runs << [tree, File.read(File.join(tree, "app.rb")), commands.first]
      [{"command" => commands.first, "exit_code" => @exits.shift, "excerpt" => "ran"}]
    end
  end

  # Sandboxes don't nest: inside one, applying another fails, and so do the tests that need the real thing. Where
  # there is no sandbox-exec at all, nothing is skipped here.
  def skip_inside_a_sandbox
    _out, status = Open3.capture2e("sandbox-exec", "-p", "(version 1)(allow default)", "/usr/bin/true")
    skip "already inside a sandbox, which cannot be nested" unless status.success?
  rescue Errno::ENOENT
    nil
  end

  NEEDS_A_SANDBOX_OF_THEIR_OWN = %w[
    test_the_line_that_ran_off_a_phone_at_695756d_cannot_reach_a_draft
    test_a_screen_check_gets_the_network_and_little_of_the_home_directory
    test_no_check_can_reach_the_keychain
    test_mktemp_works_in_the_sandbox_when_tmpdir_points_elsewhere
  ].freeze

  def setup
    skip_inside_a_sandbox if NEEDS_A_SANDBOX_OF_THEIR_OWN.include?(name)
    @tmp = Dir.mktmpdir("giraffe-harness-test-")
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
    return unless @tmp # setup skipped before it made anything

    ENV.replace(@old_env)
    FileUtils.remove_entry(@tmp)
  end

  def config(**overrides)
    overrides = overrides.transform_keys(&:to_s)
    # SQLite reads no context, and a config naming one is refused.
    context = overrides["backend"] == "sqlite" ? {} : {"context" => "+test/runs"}
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => @repo, "runs_dir" => File.join(@tmp, "runs"),
      "github_repo" => "example/app", "base" => "origin/main", "sandbox_checks" => false,
      "checks" => [[RbConfig.ruby, "-e", "abort 'wrong greeting' unless File.read('app.rb').include?('fixed')"]],
      "spec_command" => [RbConfig.ruby, "{spec}"], "runner" => "scripted",
      "workflow" => {"finish" => "PUBLISH"}).merge(context).merge(overrides))
  end

  def ticket = {"id" => "DEMO-1", "title" => "Show the requested greeting", "description" => "Show fixed and preserve existing inputs."}
  def clauses = %w[outcome:greeting constraint:input]
  def triage
    {"questions" => [], "summary" => "A requested greeting change", "ui" => false, "bug" => false, "outcome_register" => {
      "why" => "People need the requested greeting.", "actors" => [{"id" => "actor:user", "situation" => "A person reading a greeting."}],
      "positive_postconditions" => [{"id" => clauses[0], "statement" => "People see the requested greeting."}],
      "negative_face" => [{"id" => clauses[1], "statement" => "Existing input remains readable."}], "declared_gaps" => []}}
  end

  def script
    {"triage" => [triage], "investigate" => Array.new(3) { {"questions" => [], "summary" => "Greeting is in app.rb", "findings" => []} },
     "plan" => [{"questions" => [], "ui" => false,
       "implementation_plan" => {"steps" => [{"id" => "greeting", "classification" => "CONFORM", "intent" => "Change greeting and preserve input behavior",
       "outcome_ids" => clauses, "evidence" => [{"role" => "existing_pattern", "kind" => "codebase", "ref" => "app.rb:1", "claim" => "Greeting is emitted here"}]}]},
       "test_plan" => {"coverage" => clauses.map { |id| {"outcome_id" => id, "status" => "planned", "planned_node" => "VERIFY", "strategy" => "Execute the greeting check"} }}}],
     "build" => [{"output" => {"questions" => [], "summary" => "Updated greeting"}, "writes" => {"app.rb" => "puts 'fixed'\n"}}],
     "review" => [{"questions" => [], "summary" => "No blocking findings", "findings" => []}],
     "audit" => [{"questions" => [], "clauses" => clauses.map { |id| {"clause_id" => id, "verdict" => "met", "evidence" => [{"ref" => "app.rb:1", "note" => "Executed checks pass"}]} }, "missed" => [], "screens" => []}],
     "pr_body" => [{"questions" => [], "title" => "Show requested greeting", "body" => "## Description\nChanges greeting.\n\n## Notes\nExecutable checks passed."}]}
  end

  # The run's copy in Temper, read the way a restore reads it.
  def remote_of(run)
    @remote_waits = []
    @remote_backend = Giraffe::Backends.reader({"context" => "+test/runs"}, run_id: run.id, ticket: ticket["id"],
                                                                            sleeper: ->(delay) { @remote_waits << delay })
    PrGraph::Store.new(backend: @remote_backend, run_id: run.id)
  end

  def start(**overrides) = Giraffe::Run.start(config(**overrides), ticket: ticket)
  def execute(run, data = script, **kwargs)
    @runner = data.is_a?(Giraffe::Runners::Scripted) ? data : Giraffe::Runners::Scripted.new(data)
    Giraffe::Harness.new(run, runner: @runner, github: @github, **kwargs).run
  end

  def test_full_draft_path_uses_graph_exact_candidate_and_recoverable_temper_copy
    run = start(store: "mirrored")
    execute(run)
    assert_equal "draft_pr", run.state["status"]
    snapshot = run.coordinator.snapshot
    refute snapshot["terminal"], "publishing a draft cannot finish CI and bot gates"
    candidate = snapshot["published"]["candidate_sha"]
    assert_equal candidate, @git.call(@repo, "rev-parse", "refs/remotes/origin/codex/giraffe-#{run.id}")
    assert_equal 1, @github.calls.length
    reader = @runner.calls.find { |call| call[:step] == "audit" }
    refute_includes reader[:prompt], "Change greeting and preserve input behavior"
    refute reader[:writable]
    execute(Giraffe::Run.load(run.path), {})
    assert_equal 1, @github.calls.length
    remote = remote_of(run)
    target = File.join(@tmp, "restored/run.jsonl")
    remote.hydrate(target)
    restored = PrGraph::Coordinator.new(execution_path: target, run_id: run.id, session: run.state["session"]).snapshot
    assert_equal snapshot["published"], restored["published"]
    view = Giraffe::GraphView.new(run)
    graph = view.snapshot
    assert_equal "completed", graph["nodes"].find { |n| n["id"] == "PUBLISH" }["status"]
    assert_equal "runnable", graph["nodes"].find { |n| n["id"] == "CI-WATCH" }["status"]
    observed = cli("observe", run.id, "--runs-dir", run.config["runs_dir"]).fetch("run")
    refute observed["terminal"]
    assert_equal "draft_pr", observed["status"]
    assert_equal candidate, observed["candidate_sha"]
    assert_equal graph["nodes"].map { |n| [n["id"], n["status"]] }, observed["nodes"].map { |n| [n["id"], n["status"]] }
    publish = observed["nodes"].find { |node| node["id"] == "PUBLISH" }
    attempt = publish["attempts"].last
    assert_equal "completed", attempt["result"]
    assert_equal attempt["attempt_id"], publish["artifacts"].last.fetch("attempt_id")
    assert_equal 12, observed["events"].find { |event| event["e"] == "publish" }.fetch("pr")
    expected = {"repository" => "example/app", "number" => 12, "head_sha" => candidate, "github_com" => true}
    assert_equal expected, observed["publication"]
    latest = cli("observe", run.id, "--runs-dir", run.config["runs_dir"], "--after", graph["cursor"].to_s).fetch("run")
    assert_empty latest["events"]
    assert_equal expected, latest["publication"], "a refresh must retain the draft independently of the event page"
    require_relative "../lib/giraffe/control"
    live = Giraffe::Control.new(run.config).call("action" => "observe", "id" => run.id).fetch("run")
    assert_equal %w[sync promote], live["actions"], "a confirmed mirrored draft can sync or promote to Done, but cannot be cancelled"
    assert_empty view.events(after: graph["cursor"])["events"]
    assert_raises(Giraffe::Error) { view.events(after: graph["cursor"] + 1) }
  end

  def test_questions_park_and_answer_creates_fresh_context
    run = start
    data = {"triage" => [{"questions" => ["Which greeting?"]}, triage],
            "investigate" => [{"questions" => ["Which prior art should I use?"]}]}
    runner = Giraffe::Runners::Scripted.new(data)
    execute(run, runner)
    assert_equal "waiting_for_answers", run.state["status"]
    refute File.directory?(File.join(run.directory, "worktree"))
    run.answer(run.state["questions"].first["id"], text: "Use fixed")
    execute(run, runner)
    assert_equal "investigate", run.state["questions"].first["role"]
    calls = runner.calls.select { |call| call[:step] == "triage" }
    assert_equal 2, calls.length
    assert_includes calls.last[:prompt], "Use fixed"
  end

  def investigate_scope(run, data, directive)
    data["investigate"].unshift("questions" => ["Which scope should this run use?"])
    runner = Giraffe::Runners::Scripted.new(data)
    execute(run, runner)
    question = run.state.fetch("questions").first
    assert_equal "investigate", question["role"]
    yield run, question if block_given?
    run.answer(question.fetch("id"), text: directive)
    resumed = Giraffe::Run.load(run.path)
    execute(resumed, runner)
    [resumed, question]
  end

  def test_investigate_selects_one_disjunctive_alternative_for_verify
    data = script
    alternatives = [{"id" => "A", "statement" => "The greeting uses the new wording."},
                    {"id" => "B", "statement" => "The existing greeting gets a correction notice."}]
    data["triage"][0].dig("outcome_register", "positive_postconditions").first["alternatives"] = alternatives
    run, question = investigate_scope(start, data, "scope choose outcome:greeting A") do |parked, open_question|
      id = open_question.fetch("id")
      error = assert_raises(Giraffe::Error) { parked.answer(id, text: "scope choose outcome:greeting C") }
      assert_includes error.message, "unknown alternative C"
      refute parked.state.fetch("answers").key?(id)
    end
    assert_equal "draft_pr", run.state["status"]
    prompt = @runner.calls.find { |call| call[:step] == "audit" }.fetch(:prompt)
    assert_includes prompt, alternatives.first.fetch("statement")
    refute_includes prompt, alternatives.last.fetch("statement")
    audit = verification_of(run).fetch("ac_audit")
    assert_equal clauses, audit.fetch("clauses").map { |row| row["clause_id"] }
    ruling = audit.fetch("scope_rulings").first
    assert_equal ["choose", "outcome:greeting", "A", question["id"]], ruling.values_at("action", "clause_id", "alternative_id", "question_id")

    unmet = copy(verification_of(run))
    unmet["ac_audit"]["clauses"][0] = {"clause_id" => clauses.first, "verdict" => "unmet", "reason" => "The selected greeting is absent."}
    error = assert_raises(PrGraph::AcAuditContract::AuditError) do
      run.coordinator.validate_verification!(unmet, worktree: build_worktree(run))
    end
    assert_includes error.message, "unmet criteria: outcome:greeting"
  end

  def test_investigate_waiver_passes_verify_with_operator_attribution_after_reload
    data = script
    data["audit"][0]["clauses"].last.replace("clause_id" => clauses.last, "verdict" => "unmet", "reason" => "Input behavior changed.")
    reason = "The operator accepted the input change."
    data["plan"][0].dig("test_plan", "coverage").last.replace("outcome_id" => clauses.last, "status" => "uncovered", "reason" => reason)
    run, question = investigate_scope(start, data, "scope waive constraint:input -- #{reason}")
    verification = verification_of(run)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 0, verification["failures"]
    waived = verification.dig("ac_audit", "clauses").last
    assert_equal({"clause_id" => clauses.last, "verdict" => "waived", "reason" => reason, "question_id" => question["id"]}, waived)
    ruling = run.state.dig("answers", question["id"], "scope_rulings").first
    assert_equal question.fetch("attempt_id"), ruling["attempt_id"]
    assert_equal [ruling], verification.dig("ac_audit", "scope_rulings")
    verification_record = run.coordinator.snapshot.fetch("artifacts").find { |row| row["family"] == "verification" }
    assert_equal [clauses.first], verification_record.fetch("covered_outcomes")
    coverage = run.coordinator.snapshot.fetch("outcome_coverage")
    assert_equal [clauses.last], coverage.fetch("waived")
    assert_empty coverage.fetch("uncovered")
    assert_equal "covered", coverage.dig("clauses", clauses.first, "state")
    waived_coverage = coverage.dig("clauses", clauses.last)
    assert_equal "waived", waived_coverage.fetch("state")
    assert_equal ruling.slice("reason", "question_id", "attempt_id", "answer_revision"), waived_coverage.fetch("waiver")
    assert_equal ["BUILD"], waived_coverage.fetch("supports").map { |row| row.fetch("node") }.uniq

    forged = copy(verification)
    forged.dig("ac_audit", "clauses").last["question_id"] = "different-answer"
    error = assert_raises(PrGraph::AcAuditContract::AuditError) do
      run.coordinator.validate_verification!(forged, worktree: build_worktree(run))
    end
    assert_includes error.message, "do not match the operator"
  end

  def workflow_node(kind, before, **fields)
    {"id" => "w-#{kind}", "kind" => kind, "name" => kind.capitalize, "before" => before,
     "after" => []}.merge(fields.transform_keys(&:to_s))
  end

  def test_workflow_stops_after_plan_and_never_admits_a_writer
    options = {"model" => "haiku", "budget" => 0.5, "prompt" => "Preserve input"}
    run = start(workflow_models: ["haiku"], workflow: {"finish" => "PLAN", "settings" => {"PLAN" => options}})
    execute(run)
    assert_equal "planned", run.state["status"]
    assert_equal "plan", @runner.calls.last[:step]
    assert_equal "haiku", @runner.calls.last[:model]
    assert_equal 0.5, @runner.calls.last[:budget_usd]
    assert_includes @runner.calls.last[:prompt], "Preserve input"
    assert_raises(PrGraph::Coordinator::CoordinatorError) { run.coordinator.start("BUILD", worktree: File.join(run.directory, "worktree")) }
    execute(Giraffe::Run.load(run.path), {})
    assert_empty @runner.calls
    assert_empty @github.calls
    assert_raises(Giraffe::Error) { run.cancel }
    refute run.cancel_requested?
  end

  def test_a_pre_delivery_workflow_pin_can_resume_through_its_original_ending
    settings = config(workflow: {"finish" => "PLAN"})
    previous_signature = "9415ed914ccb923b0ed53843ac01e56d6a247df46779e2a6a4f28751b003703b"
    pin = settings.pinned["workflow_snapshot"].except("digest").merge("contract" => previous_signature)
    pin["digest"] = Giraffe::Workflows::Contract.digest(pin)
    run = Giraffe::Run.start(settings.pinned(pin), ticket: ticket)
    data = script
    data["triage"].unshift("questions" => ["Which greeting?"])
    runner = Giraffe::Runners::Scripted.new(data)
    execute(run, runner)
    run.answer(run.state["questions"].first["id"], text: "Keep it friendly")
    resumed = Giraffe::Run.load(run.path)
    execute(resumed, runner)
    assert_equal "planned", resumed.state["status"]
    assert_equal previous_signature, resumed.workflow["contract"]
    assert_empty @github.calls
  end

  def test_workflow_replays_question_check_and_review_then_stops_at_verify
    nodes = [workflow_node("question", "BUILD", prompt: "Preferred greeting?"),
             workflow_node("review", "VERIFY", prompt: "Verify localization", after: ["w-check"]),
             workflow_node("check", "VERIFY", check: "Check 1")]
    run = start(workflow: {"finish" => "VERIFY", "nodes" => nodes})
    data = script
    data["review"] *= 2
    runner = Giraffe::Runners::Scripted.new(data)
    execute(run, runner)
    question = run.state["questions"].first
    assert_equal "Preferred greeting?", question["text"]
    run.answer(question.fetch("id"), text: "Keep it friendly")
    run = Giraffe::Run.load(run.path)
    execute(run, runner)
    assert_equal "verified", run.state["status"]
    local = cli("observe", run.id, "--runs-dir", run.config["runs_dir"]).fetch("run")
    assert_nil local["publication"]
    refute_includes local["steps"], "PUBLISH"
    publish = local["nodes"].find { |node| node["id"] == "PUBLISH" }
    assert_equal ["out_of_scope", "finish at verify: this run ends before PUBLISH"], publish.values_at("run_state", "reason")
    assert_includes runner.calls.find { |c| c[:step] == "build" }[:prompt], "Keep it friendly"
    review = runner.calls.select { |c| c[:step] == "review" }.last
    assert_includes review[:prompt], "Verify localization"
    refute review[:writable]
    assert_equal %w[w-question w-check w-review], run.state.dig("runtime", "workflow_progress").keys
    assert_raises(PrGraph::Coordinator::CoordinatorError) { run.coordinator.start("PUBLISH", worktree: File.join(run.directory, "worktree")) }
    assert_empty @github.calls
  end

  def test_workflow_requires_an_explicit_decision_on_the_exact_verified_candidate
    require_relative "../lib/giraffe/controller"
    nodes = [workflow_node("approval", "PUBLISH", prompt: "Review the greeting")]
    run = start(workflow: {"nodes" => nodes, "finish" => "PUBLISH"})
    execute(run)
    question = run.state["questions"].first
    assert_equal "approval", question["kind"]
    tree = File.join(run.directory, "worktree")
    assert_equal @git.head(tree), question.fetch("candidate_sha")
    assert_raises(PrGraph::Coordinator::CoordinatorError) { run.coordinator.start("PUBLISH", worktree: tree) }
    assert_raises(Giraffe::Error) { run.answer(question["id"], text: "Yes") }
    execute(Giraffe::Run.load(run.path), {})
    assert_empty @github.calls
    revision = run.state["revision"]
    changed = File.join(tree, "not-approved")
    File.write(changed, "unreviewed")
    approval = Giraffe::Controller.new(expected_revision: revision)
    assert_raises(Giraffe::Error) { approval.change(run, command: "approve", args: [question["id"]]) }
    File.unlink(changed)
    approval.change(run, command: "approve", args: [question["id"]])
    assert_equal "paused", run.state["status"]
    assert_empty @github.calls
    run = Giraffe::Run.load(run.path)
    execute(run, script)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 1, @github.calls.size
  end

  def test_approval_records_the_actor_and_exposes_the_gate_view
    require_relative "../lib/giraffe/controller"
    run = start(workflow: {"finish" => "PUBLISH", "nodes" => [workflow_node("approval", "PUBLISH", prompt: "Review the greeting")]})
    execute(run)
    question = run.state["questions"].first
    assert_equal @git.head(File.join(run.directory, "worktree")), question["candidate_sha"]
    assert_match(/1 file changed/, question["diff_summary"])
    assert_match(/\A[0-9a-f]{64}\z/, question["verification_sha256"])
    refute_includes JSON.generate(question), run.directory
    Giraffe::Workflows::Approval.new(run, id: question["id"], actor: "alex", request_id: "req-1").accept!
    row = run.state.dig("runtime", "workflow_progress", "w-approval")
    assert_equal %w[Approved alex req-1], row.values_at("result", "actor", "request_id")
    assert row["approved_at"]
  end

  def test_requesting_changes_blocks_publication_and_keeps_the_run_paused
    require_relative "../lib/giraffe/controller"
    run = start(workflow: {"finish" => "PUBLISH", "nodes" => [workflow_node("approval", "PUBLISH", prompt: "Review the greeting")]})
    execute(run)
    question = run.state["questions"].first
    Giraffe::Workflows::Approval.new(run, id: question["id"], actor: "alex", request_id: "req-2").request_changes!("Reword it")
    row = run.state.dig("runtime", "workflow_progress", "w-approval")
    assert_equal %w[ChangesRequested alex req-2 Reword\ it], row.values_at("result", "actor", "request_id", "note")
    refute row.key?("approved_at")
    assert_equal "paused", run.state["status"]
    assert_raises(PrGraph::Coordinator::CoordinatorError) { run.coordinator.start("PUBLISH", worktree: File.join(run.directory, "worktree")) }
    assert_empty @github.calls
  end

  def test_workflow_blocks_and_retries_a_failed_check_without_rebuilding
    gate = workflow_node("check", "VERIFY", check: "Extra")
    proof = File.join(@tmp, "ready")
    run = start(workflow_checks: {"Extra" => ["test", "-f", proof]}, workflow: {"nodes" => [gate], "finish" => "VERIFY"})
    assert_match(/Check exited/, assert_raises(Giraffe::Error) { execute(run) }.message)
    assert_equal "failed", run.state.dig("runtime", "workflow_progress", "w-check", "status")
    assert_empty @github.calls
    File.write(proof, "ready")
    execute(run)
    assert_equal ["audit"], @runner.calls.map { |c| c[:step] }
    assert_equal 2, run.state.dig("runtime", "workflow_progress", "w-check", "iteration")
    assert_equal "verified", run.state["status"]
    row = Giraffe::GraphView.new(run).snapshot["nodes"].find { |node| node["id"] == "w-check" }
    assert_equal %w[failed completed], row["attempts"].map { |a| a["state"] }
    assert row["attempts"].all? { |a| a["evidence_sha256"]&.size == 64 }
    refute_includes JSON.generate(row), proof
  end

  def test_a_past_attempt_exposes_its_definition_settings_and_evidence
    run = start(workflow: {"finish" => "PUBLISH", "settings" => {"PLAN" => {"prompt" => "Be brief"}}})
    execute(run)
    nodes = Giraffe::GraphView.new(run).snapshot["nodes"].to_h { |node| [node["id"], node] }
    plan = nodes.fetch("PLAN")["attempts"].last
    assert_equal run.workflow["id"], plan.dig("definition", "id")
    assert_equal run.workflow["digest"], plan.dig("definition", "digest")
    assert_equal Giraffe::Workflows::Contract.digest({"prompt" => "Be brief"}), plan["settings_sha256"]
    build = nodes.fetch("BUILD")["attempts"].last
    assert_equal Giraffe::Workflows::Contract.digest({}), build["settings_sha256"]
    assert_equal 64, build["evidence_digests"].fetch("implementation_plan").size
    assert_equal 64, plan["evidence_digests"].fetch("triage_brief").size
    assert_equal 64, plan["evidence_digests"].fetch("investigation_report").size
    assert_equal 64, plan["evidence_digests"].fetch("repro_report").size
    assert_empty plan["evidence_digests"].keys & %w[implementation_plan]
  end

  def repair_runner(edit: true)
    data = script
    first = copy(data["audit"].first)
    first["clauses"][0] = {"clause_id" => clauses[0], "verdict" => "unmet", "reason" => "Adjust greeting"}
    data["audit"].unshift(first)
    data["build"] << {"output" => {"questions" => [], "summary" => edit ? "Changed greeting" : "No edit"},
                      "writes" => edit ? {"app.rb" => "puts 'fixed again'\n"} : {}}
    data["review"] *= 2
    Giraffe::Runners::Scripted.new(data)
  end

  def test_workflow_repair_reopens_the_gate_before_the_next_build
    require_relative "../lib/giraffe/controller"
    runner = repair_runner
    gate = workflow_node("approval", "BUILD", prompt: "Permit this build?")
    run = start(workflow: {"finish" => "VERIFY", "nodes" => [gate]})
    controller = Giraffe::Controller.new({})
    execute(run, runner)
    first = run.state["questions"].fetch(0)["id"]
    controller.change(run, command: "approve", args: [first])
    execute(run, runner)
    assert_equal "waiting_for_answers", run.state["status"]
    assert_equal 1, runner.calls.count { |call| call[:step] == "build" }
    second = run.state["questions"].fetch(0)["id"]
    refute_equal first, second
    assert_raises(Giraffe::Error) { controller.change(run, command: "approve", args: [first]) }
    assert_raises(PrGraph::Coordinator::CoordinatorError) { run.coordinator.start("BUILD", worktree: File.join(run.directory, "worktree")) }
    controller.change(run, command: "approve", args: [second])
    execute(run, runner)
    assert_equal "verified", run.state["status"]
    assert_equal 2, runner.calls.count { |call| call[:step] == "build" }
    node = Giraffe::GraphView.new(run).snapshot["nodes"].find { |row| row["id"] == "w-approval" }
    assert_equal %w[superseded completed], node["attempts"].map { |attempt| attempt["state"] }
  end

  def test_workflow_repair_requires_a_new_decision_on_the_new_candidate
    require_relative "../lib/giraffe/controller"
    runner = repair_runner
    gate = workflow_node("approval", "VERIFY", prompt: "May this candidate go to Verify?")
    run = start(workflow: {"finish" => "VERIFY", "nodes" => [gate]})
    execute(run, runner)
    question = run.state["questions"].fetch(0)
    Giraffe::Controller.new({}).change(run, command: "approve", args: [question["id"]])
    execute(run, runner)
    assert_equal "waiting_for_answers", run.state["status"]
    next_question = run.state["questions"].fetch(0)
    refute_equal question["candidate_sha"], next_question["candidate_sha"]
    refute_equal question["id"], next_question["id"]
    assert_raises(Giraffe::Error) { Giraffe::Controller.new({}).change(run, command: "approve", args: [question["id"]]) }
    assert_raises(PrGraph::Coordinator::CoordinatorError) { run.coordinator.start("VERIFY", worktree: File.join(run.directory, "worktree")) }
    row = Giraffe::GraphView.new(run).snapshot["nodes"].find { |node| node["id"] == "w-approval" }
    assert_equal %w[superseded waiting_for_answers], row["attempts"].map { |a| a["state"] }
    refute row.key?("approved_at")
    Giraffe::Controller.new({}).change(run, command: "approve", args: [next_question["id"]])
    execute(run, runner)
    assert_equal "verified", run.state["status"]
    assert_empty @github.calls
  end

  def answer_reopened_gate(reply)
    gate = workflow_node("question", "BUILD", prompt: "Which greeting?")
    run = start(workflow: {"finish" => "VERIFY", "nodes" => [gate]})
    runner = repair_runner(edit: false)
    ["Hello", reply].each do |answer|
      execute(run, runner)
      question = run.state["questions"].fetch(0)
      assert_equal "w-question", question["node_id"]
      run.answer(question["id"], text: answer)
    end
    execute(run, runner)
    run
  end

  def test_workflow_repeated_reply_is_not_new_evidence_for_an_unchanged_failed_candidate
    run = answer_reopened_gate("Hello")
    assert_equal "waiting_for_answers", run.state["status"]
    question = run.state["questions"].fetch(0)
    assert_match(/VERIFY stays red/, question.fetch("text"))
    assert_equal 1, calls_to("audit").size
    assert_equal 1, calls_to("review").size
    assert_empty @github.calls
    run.answer(question["id"], text: "Verified the requested greeting locally.")
    execute(run, @runner)
    assert_equal "verified", run.state["status"]
  end

  def test_workflow_changed_reply_can_inform_a_repair_without_an_edit
    run = answer_reopened_gate("The existing greeting matches the updated wording.")
    assert_equal "verified", run.state["status"]
    assert_equal 2, calls_to("audit").size
  end

  def test_workflow_independent_review_holds_publish_for_a_blocking_finding
    data = script
    finding = {"id" => "greeting", "severity" => "blocking", "file" => "app.rb", "reason" => "Check the name"}
    data["review"] << {"questions" => [], "summary" => "Possible regression", "findings" => [finding]}
    run = start(workflow: {"nodes" => [workflow_node("review", "PUBLISH", prompt: "Check name handling")]})
    error = assert_raises(Giraffe::Error) { execute(run, data) }
    assert_includes error.message, "1 blocking finding in app.rb"
    refute_includes error.message, finding["reason"]
    observed = cli("observe", run.id, "--runs-dir", run.config["runs_dir"]).fetch("run")
    assert_includes observed["error"], "app.rb"
    refute_includes JSON.generate(observed), finding["reason"]
    assert_equal "paused", run.state["status"]
    assert_equal "failed", run.state.dig("runtime", "workflow_progress", "w-review", "status")
    assert_raises(PrGraph::Coordinator::CoordinatorError) { run.coordinator.start("PUBLISH", worktree: File.join(run.directory, "worktree")) }
    assert_empty @github.calls
  end

  # Puts the class in as a node's step for the block, whatever was there.
  def with_step(name, step)
    original = Giraffe::Steps.send(:remove_const, name) if Giraffe::Steps.const_defined?(name, false)
    Giraffe::Steps.const_set(name, step)
    yield
  ensure
    Giraffe::Steps.send(:remove_const, name)
    Giraffe::Steps.const_set(name, original) if original
  end

  def test_a_step_object_does_its_node_through_its_context_and_the_other_steps_carry_on
    brief = triage.merge("ticket" => ticket)
    context = nil
    step = Class.new do
      define_method(:call) do |given|
        context = given
        given.put("triage_brief", content: brief)
        given.checkpoint("probe", value: "seen")
        given.finish
      end
    end
    run = start
    checks = Giraffe::Checks.new(run.config, command: @command)
    with_step(:Triage, step) { execute(run, script.except("triage"), checks: checks) }
    assert_equal "draft_pr", run.state["status"]
    assert_equal "TRIAGE", context.node
    assert_equal run.coordinator.snapshot["attempts"].find { |_id, row| row["node"] == "TRIAGE" }.first, context.attempt
    assert_same run, context.run
    assert_same checks, context.checks
    assert_same @github, context.github
    assert_equal "seen", run.state.dig("runtime", "probe")
    refute @runner.calls.any? { |call| call[:step] == "triage" }, "the mixin method ran as well"
  end

  def test_a_run_gets_the_runner_its_configuration_names
    assert_instance_of Giraffe::Runners::Claude, Giraffe::Runners.for(start(runner: "claude"), command: @command)
    assert_instance_of Giraffe::Runners::Scripted, Giraffe::Runners.for(start(runner: "scripted"), command: @command)
  end

  def test_a_context_puts_what_its_attempt_already_put_once_and_refuses_different_evidence
    run = start
    services = Giraffe::Services.new(git: @git, checks: nil, github: @github, model: nil)
    context = Giraffe::StepContext.new(run: run, services: services, node: "TRIAGE", attempt: run.coordinator.start("TRIAGE").fetch("attempt_id"))
    brief = triage.merge("ticket" => ticket)
    2.times { context.put("triage_brief", content: brief) }
    assert_equal 1, run.coordinator.snapshot["artifacts"].count { |row| row["family"] == "triage_brief" }
    error = assert_raises(Giraffe::Error) { context.put("triage_brief", content: brief.merge("summary" => "changed")) }
    assert_equal "recovery would replace triage_brief with different evidence", error.message
  end

  def test_extra_evidence_is_bound_to_the_current_candidate
    run = start
    services = Giraffe::Services.new(git: @git, checks: nil, github: @github, model: nil)
    open_attempt = run.coordinator.start("TRIAGE").fetch("attempt_id")
    at = lambda do |candidate, attempt = open_attempt|
      Class.new(Giraffe::StepContext) { define_method(:current_candidate) { candidate } }
        .new(run: run, services: services, node: "TRIAGE", attempt: attempt)
    end
    brief = triage.merge("ticket" => ticket)
    error = assert_raises(Giraffe::Error) { at.call("b" * 40).put("triage_brief", content: brief, extra: true, candidate: "a" * 40) }
    assert_match(/not the current candidate/, error.message)
    assert_empty run.coordinator.snapshot["artifacts"].select { |row| row["family"] == "triage_brief" }

    at.call("a" * 40).put("triage_brief", content: brief, extra: true, candidate: "a" * 40)
    # A later attempt only reads, so it needs no open attempt of its own.
    later = at.call("b" * 40, "a-later-attempt")
    assert_nil later.previous_artifact("triage_brief", extra: true), "proof for the earlier candidate was reused"
    assert_equal brief, later.previous_artifact("triage_brief")
    assert_equal brief, at.call("a" * 40, "a-later-attempt").previous_artifact("triage_brief", extra: true)
  end

  def test_dirty_source_fails_before_any_model
    File.write(File.join(@repo, "unrelated.txt"), "private work")
    run = start
    assert_raises(Giraffe::Error) { execute(run) }
    assert_empty @runner.calls
    assert_equal "paused", run.state["status"]
    assert_empty @github.calls
  end

  # What a step put under a family, read from the file the coordinator holds it in.
  def kept_artifact(run, family)
    record = run.coordinator.snapshot["artifacts"].find { |row| row["family"] == family && row["status"] == "current" }
    JSON.parse(File.read(File.join(run.directory, record["content_ref"])))
  end

  # What each call to a role was shown, apart from its instructions.
  def inputs_of_calls_to(role) = calls_to(role).map { |call| JSON.parse(call[:prompt].lines.last).fetch("inputs") }

  def test_the_steps_before_build_put_what_the_later_steps_read_and_ask_what_their_prompts_expect
    File.write(File.join(@repo, "app.rb"), "puts 'not pushed'\n")
    @git.commit(@repo, message: "ahead of origin/main")
    base = @git.call(@repo, "rev-parse", "origin/main")
    data = script
    data["investigate"] = %w[ticket prior_art codebase].map { |perspective| {"questions" => [], "summary" => "Read the #{perspective}", "findings" => []} }
    data["build"] = [Giraffe::Error.new("stopped at BUILD")]
    run = start(screen_checks: [["true"]])
    assert_equal "stopped at BUILD", assert_raises(Giraffe::Error) { execute(run, data) }.message
    tree = File.join(run.directory, "worktree")
    brief = triage.merge("ticket" => ticket)
    assert_equal %w[triage_brief worktree_manifest investigation_report repro_report implementation_plan test_plan],
                 run.coordinator.snapshot["artifacts"].map { |row| row["family"] }
    assert_equal brief, kept_artifact(run, "triage_brief")
    assert_equal({"branch" => "codex/giraffe-#{run.id}", "base_sha" => base}, kept_artifact(run, "worktree_manifest"))
    assert_equal base, run.state.dig("runtime", "base_sha"), "the base the worktree was cut from is kept for the steps after it"
    assert_equal({"reports" => %w[ticket prior_art codebase].zip(data["investigate"]).to_h}, kept_artifact(run, "investigation_report"))
    assert_equal({"status" => "not_applicable", "base_sha" => base, "reason" => "Ticket triage identifies a feature, not a reported defect."},
                 kept_artifact(run, "repro_report"))
    assert_equal data["plan"][0]["implementation_plan"], kept_artifact(run, "implementation_plan")
    assert_equal data["plan"][0]["test_plan"], kept_artifact(run, "test_plan")
    assert_equal false, run.state.dig("runtime", "ui")
    assert_equal [["triage", @repo, false], *[["investigate", tree, false]] * 3, ["plan", tree, false], ["build", tree, true]],
                 @runner.calls.map { |call| call.values_at(:step, :cwd, :writable) }
    assert_equal [{"ticket" => ticket}], inputs_of_calls_to("triage")
    assert_equal %w[ticket prior_art codebase].map { |perspective| {"ticket" => ticket, "perspective" => perspective, "triage" => brief} }, inputs_of_calls_to("investigate")
    assert_equal [{"ticket" => ticket, "triage" => brief, "investigation" => kept_artifact(run, "investigation_report"),
                   "reproduction" => kept_artifact(run, "repro_report"), "screen_checks" => [["true"]]}], inputs_of_calls_to("plan")
  end

  def test_read_only_model_mutation_is_refused
    run = start
    data = script
    data["triage"] = [lambda { |request| File.write(File.join(request[:cwd], "app.rb"), "changed"); triage }]
    assert_raises(Giraffe::Error) { execute(run, data) }
    assert_empty @github.calls
  end

  def test_invalid_model_output_cannot_advance
    run = start
    invalid = {"output" => {"questions" => [], "summary" => "thin"}, "cost_usd" => 0.12}
    assert_raises(Giraffe::InvalidOutput) { execute(run, {"triage" => [invalid, invalid]}) }
    assert_equal ["TRIAGE"], run.coordinator.snapshot["attempts"].values.map { |row| row["node"] }
    assert_equal 0.24, spent(run), "both refused calls still cost what they reported"
    assert_empty @github.calls
  end

  def test_state_carrying_a_secret_is_refused_as_a_harness_error
    error = assert_raises(Giraffe::Error) { Giraffe::Run.start(config, ticket: ticket.merge("description" => "token ghp_#{'a' * 36}")) }
    assert_match(/secret pattern/, error.message)
  end

  def test_check_excerpt_cut_inside_a_character_is_still_json
    checks = Giraffe::Checks.new(config, command: @command)
    result = checks.run(@tmp, commands: [[RbConfig.ruby, "-e", 'print "é" * 7000 + "x"']]).first
    assert JSON.generate(result)
  end

  def test_unsafe_configuration_is_refused_before_execution
    assert_raises(Giraffe::Error) { config(checks: []) }
    assert_raises(Giraffe::Error) { config(dryRun: true) }
    assert_match(/spec_command/, assert_raises(Giraffe::Error) { config(spec_command: []) }.message)
    assert_match(/naming \{spec\}/, assert_raises(Giraffe::Error) { config(spec_command: ["rspec"]) }.message)
    assert_match(/naming \{spec\}/, assert_raises(Giraffe::Error) { config(spec_command: ["{spec}", 1]) }.message)
    assert_match(/--flag=\{line\}/, assert_raises(Giraffe::Error) { config(spec_command: ["rspec", "{spec}", "--line", "{line}"]) }.message)
    assert_match(/screen_checks/, assert_raises(Giraffe::Error) { config(screen_checks: "npm run horde") }.message)
  end

  def test_backends_build_temper_for_a_mirror_and_a_reader_from_a_configuration_that_names_it_or_none
    [:mirror, :reader].each do |role|
      [{}, {"backend" => "temper"}].each do |named|
        backend = Giraffe::Backends.public_send(role, named.merge("context" => "+test/runs"), run_id: SecureRandom.uuid, ticket: ticket["id"])
        assert_instance_of Giraffe::Backends::Temper, backend
        assert_equal "+test/runs", backend.to_s
        refute backend.holds_run?
        backend.open!
        assert backend.holds_run?
      end
      error = assert_raises(Giraffe::Error) { Giraffe::Backends.public_send(role, {"backend" => "postgres"}, run_id: SecureRandom.uuid, ticket: ticket["id"]) }
      assert_match(/unknown backend postgres/, error.message)
    end
  end

  def test_backends_build_sqlite_for_a_mirror_and_a_reader_naming_the_database
    path = sqlite_path
    id = SecureRandom.uuid
    mirror = sqlite_mirror(path, id)
    reader = Giraffe::Backends.reader(sqlite_settings(path), run_id: id, ticket: ticket["id"])
    [mirror, reader].each do |backend|
      assert_instance_of Giraffe::Backends::Sqlite, backend
      assert_equal path, backend.to_s
    end
    refute mirror.holds_run?
    refute File.exist?(path), "asking whether a run exists must not create the database"
    mirror.open!
    assert mirror.holds_run?
    assert reader.holds_run?
  end

  def test_a_mirror_keeps_commits_in_commit_order_with_their_kind_precedence_and_correlation
    path = sqlite_path
    id = SecureRandom.uuid
    backend = sqlite_mirror(path, id).open!
    kinds = [PrGraph::Shapes::EVENT_LOG, PrGraph::Shapes::MANIFEST, PrGraph::Shapes::EVENT_LOG, PrGraph::Shapes::ARTIFACT_LOG]
    committed = kinds.each_with_index.map do |kind, index|
      content = {"transition_id" => "t#{index}", "events" => [{"seq" => 9 - index}]}
      backend.commit(kind: kind, content: content, precedence: 9 - index, correlation: "c#{index}")
      [kind, 9 - index, "c#{index}", content]
    end
    assert_equal committed.select { |row| row[0] == PrGraph::Shapes::EVENT_LOG }.map(&:last), backend.contents(PrGraph::Shapes::EVENT_LOG)
    stored = sqlite_select(path, "SELECT kind, precedence, correlation, content FROM records WHERE run_id = ? ORDER BY id", id)
    assert_equal committed.map { |kind, precedence, correlation, _| [kind, precedence, correlation] }, stored.map { |row| row.first(3) }
    assert_equal committed.map(&:last), stored.map { |row| JSON.parse(row.last) }
  end

  def test_two_runs_in_one_database_each_see_only_their_own_records
    path = sqlite_path
    first, second = Array.new(2) { sqlite_mirror(path, SecureRandom.uuid).open! }
    first.commit(kind: PrGraph::Shapes::MANIFEST, content: {"name" => "a", "text" => "one"}, precedence: 0, correlation: "x")
    second.commit(kind: PrGraph::Shapes::MANIFEST, content: {"name" => "b", "text" => "two"}, precedence: 0, correlation: "y")
    assert_equal [{"name" => "a", "text" => "one"}], first.contents(PrGraph::Shapes::MANIFEST)
    assert_equal [{"name" => "b", "text" => "two"}], second.contents(PrGraph::Shapes::MANIFEST)
  end

  def test_opening_a_run_twice_leaves_one_row_for_it
    path = sqlite_path
    id = SecureRandom.uuid
    2.times { sqlite_mirror(path, id).open! }
    sqlite_mirror(path, id).open!.open!
    assert_equal [[id]], sqlite_select(path, "SELECT run_id FROM runs")
  end

  # Every append reads a kind's records for its run back, and one file holds many runs, so that read has to come from the
  # index, already in commit order, instead of scanning every run's records. A file made before the index existed gets it
  # the next time a mirror opens it.
  def test_a_kinds_records_are_read_through_an_index_and_a_file_without_one_gains_it_on_the_next_open
    path = sqlite_path
    id = SecureRandom.uuid
    plan = lambda do
      sql = "EXPLAIN QUERY PLAN SELECT content FROM records WHERE run_id = ? AND kind = ? ORDER BY id"
      sqlite_select(path, sql, id, PrGraph::Shapes::EVENT_LOG).map(&:last).join("; ")
    end
    sqlite_mirror(path, id).open!
    assert_match(/USING INDEX records_by_run_kind/, plan.call)
    refute_match(/TEMP B-TREE/, plan.call, "the index also returns the records in the order they were committed")
    sqlite_exec(path, "DROP INDEX records_by_run_kind")
    refute_match(/INDEX/, plan.call)
    sqlite_mirror(path, id).open!
    assert_match(/USING INDEX records_by_run_kind/, plan.call)
  end

  def test_the_same_record_committed_twice_is_appended_twice_and_read_once
    path, id = sqlite_path, SecureRandom.uuid
    backend = sqlite_mirror(path, id)
    store = PrGraph::Store.new(backend: backend, run_id: id).open!
    content = {"transition_id" => SecureRandom.uuid, "events" => [{"seq" => 1, "e" => "node"}]}
    2.times { store.commit(kind: PrGraph::Store::EVENT_LOG, content: content, precedence: 1, correlation: id) }
    assert_equal 2, sqlite_select(path, "SELECT count(*) FROM records WHERE run_id = ?", id).dig(0, 0)
    assert_equal content["events"], PrGraph::HydrationRecords.new(PrGraph::StoreRecords.new(backend: backend, run_id: id), basename: "run").read.journals.fetch(".jsonl")
  end

  def test_a_mirrored_run_on_sqlite_writes_as_it_goes_syncs_and_never_changes_a_row_it_wrote
    path = sqlite_path
    run = start(store: "mirrored", backend: "sqlite", database: path)
    before = {records: sqlite_select(path, "SELECT * FROM records ORDER BY id"), runs: sqlite_select(path, "SELECT * FROM runs")}
    refute_empty before[:records]
    assert run.sync["synced"]
    execute(run)
    sqlite_mirror(path, run.id).open!
    assert Giraffe::Run.load(run.path).sync["synced"]
    after = sqlite_select(path, "SELECT * FROM records ORDER BY id")
    assert_operator after.length, :>, before[:records].length
    assert_equal before[:records], after.first(before[:records].length)
    assert_equal before[:runs], sqlite_select(path, "SELECT * FROM runs")
  end

  def test_a_stored_kind_map_that_differs_from_this_release_is_refused_for_a_mirror_and_a_reader
    path = sqlite_path
    id = SecureRandom.uuid
    sqlite_mirror(path, id).open!
    sqlite_exec(path, "UPDATE runs SET kind_map = ? WHERE run_id = ?", JSON.generate("giraffe-run-event-log" => "giraffe-run-event-log-0000000000000000"), id)
    [-> { sqlite_mirror(path, id).open! }, -> { Giraffe::Backends.reader(sqlite_settings(path), run_id: id, ticket: ticket["id"]).holds_run? }].each do |attempt|
      error = assert_raises(PrGraph::Store::Error) { attempt.call }
      assert_match(/run uses different contracts; resume it with its pinned Giraffe release/, error.message)
    end
  end

  def test_sqlite_mirror_accepts_the_pre_activity_schema_pin
    path = sqlite_path
    run = start(store: "mirrored", backend: "sqlite", database: path)
    previous = Giraffe::Backends::KindMap.current(PrGraph::Shapes.build(activity: false))
    sqlite_exec(path, "UPDATE runs SET kind_map = ? WHERE run_id = ?", JSON.generate(previous), run.id)
    run = Giraffe::Run.load(run.path)
    run.update(status: "waiting_for_answers", questions: [{"id" => "q", "text" => "Which greeting?"}])
    assert run.sync["synced"]
    assert_equal %w[run_start question pause], sqlite_events(path, run.id).map { |event| event.fetch("e") }
  end

  def test_a_reader_on_a_missing_database_names_the_path_and_creates_nothing
    path = sqlite_path
    reader = Giraffe::Backends.reader(sqlite_settings(path), run_id: SecureRandom.uuid, ticket: ticket["id"])
    error = assert_raises(PrGraph::Store::Error) { reader.holds_run? }
    assert_includes error.message, path
    refute File.exist?(path)
  end

  def test_restore_from_a_missing_database_names_the_path_and_creates_neither_it_nor_the_destination
    path = sqlite_path
    destination = File.join(@tmp, "restored")
    result = @command.capture([RbConfig.ruby, File.join(ROOT, "bin/giraffe"), "restore", SecureRandom.uuid, "--database", path,
                               "--ticket", ticket["id"], "--destination", destination], cwd: @tmp)
    refute_equal 0, result["status"]
    assert_includes JSON.parse(result["stderr"]).fetch("error"), path
    refute File.exist?(path)
    refute File.exist?(destination)
  end

  def test_a_database_without_the_run_holds_no_run_for_it
    path = sqlite_path
    sqlite_mirror(path, SecureRandom.uuid).open!
    id = SecureRandom.uuid
    reader = Giraffe::Backends.reader(sqlite_settings(path), run_id: id, ticket: ticket["id"])
    refute reader.holds_run?
    error = assert_raises(PrGraph::Store::Error) { PrGraph::Store.new(backend: reader, run_id: id).latest_checkpoint }
    assert_equal "#{path} holds no run #{id}", error.message
  end

  def test_two_processes_committing_to_one_database_both_succeed_without_a_lock_error
    require "sqlite3"
    path = sqlite_path
    ids = Array.new(2) { SecureRandom.uuid }
    pids = ids.each_with_index.map do |id, n|
      fork do
        backend = sqlite_mirror(path, id).open!
        200.times { |i| backend.commit(kind: PrGraph::Shapes::MANIFEST, content: {"name" => "n#{i}", "text" => "p#{n}"}, precedence: i, correlation: id) }
        exit!(0)
      rescue Exception => e # rubocop:disable Lint/RescueException
        File.write(File.join(@tmp, "child-#{n}.err"), e.message)
        exit!(1)
      end
    end
    pids.each { |pid| assert Process.wait2(pid).last.success?, Dir[File.join(@tmp, "child-*.err")].map { |file| File.read(file) }.join("; ") }
    ids.each do |id|
      names = sqlite_select(path, "SELECT content FROM records WHERE run_id = ? ORDER BY id", id).map { |row| JSON.parse(row.first)["name"] }
      assert_equal Array.new(200) { |i| "n#{i}" }, names
    end
  end

  def test_choosing_sqlite_without_the_gem_fails_naming_the_install_and_prints_no_backtrace
    shim = File.join(@tmp, "shim")
    FileUtils.mkdir_p(shim)
    File.write(File.join(shim, "sqlite3.rb"), "raise LoadError, 'cannot load such file -- sqlite3'\n")
    ticket_file = File.join(@tmp, "ticket.json")
    config_file = File.join(@tmp, "giraffe.json")
    File.write(ticket_file, JSON.generate(ticket))
    File.write(config_file, JSON.generate(config(store: "mirrored", backend: "sqlite", database: sqlite_path).data))
    result = @command.capture([RbConfig.ruby, "-I", shim, File.join(ROOT, "bin/giraffe"), "start", "--ticket-file", ticket_file, "--config", config_file], cwd: @tmp)
    refute_equal 0, result["status"]
    assert_includes JSON.parse(result["stderr"]).fetch("error"), "gem install sqlite3"
    refute_match(/\.rb:\d+/, result["stderr"])
  end

  def test_a_temper_run_never_loads_the_sqlite_gem
    config_file = File.join(@tmp, "giraffe.json")
    ticket_file = File.join(@tmp, "ticket.json")
    File.write(config_file, JSON.generate(config(store: "mirrored").data))
    File.write(ticket_file, JSON.generate(ticket))
    code = 'require "json"; require ARGV[0]; run = Giraffe::Run.start(Giraffe::Config.load(ARGV[1]), ticket: JSON.parse(File.read(ARGV[2]))); ' \
           'run.sync; puts $LOADED_FEATURES.grep(/sqlite3/).inspect'
    output = @command.run!([RbConfig.ruby, "-e", code, File.join(ROOT, "lib/giraffe/harness"), config_file, ticket_file], cwd: @tmp)
    assert_equal "[]", output.lines.last.strip
  end

  def test_sqlite_outage_then_sync_adds_only_the_missing_rows_and_repeats_add_none
    path = sqlite_path
    run = start(store: "mirrored", backend: "sqlite", database: path)
    before = sqlite_select(path, "SELECT * FROM records ORDER BY id")
    loaded = Giraffe::Run.load(run.path)
    during_sqlite_outage(path) do
      loaded.coordinator.start("TRIAGE")
      refute loaded.sync["synced"]
    end
    assert_equal before, sqlite_select(path, "SELECT * FROM records ORDER BY id"), "nothing reaches the database during the outage"
    assert loaded.sync["synced"]
    synced = sqlite_select(path, "SELECT * FROM records ORDER BY id")
    assert_equal before, synced.first(before.length)
    assert_equal loaded.events.length, sqlite_events(path, run.id).length
    2.times { assert loaded.sync["synced"] }
    assert_equal synced, sqlite_select(path, "SELECT * FROM records ORDER BY id")
  end

  def test_sqlite_sync_reports_a_diverged_history_naming_the_database_not_temper
    path = sqlite_path
    run = start(store: "mirrored", backend: "sqlite", database: path)
    assert run.sync["synced"]
    stray = {"transition_id" => SecureRandom.uuid, "events" => [{"seq" => 99, "e" => "stray"}]}
    sqlite_exec(path, "INSERT INTO records (run_id, kind, content, precedence, correlation) VALUES (?, ?, ?, ?, ?)",
                run.id, PrGraph::Shapes::EVENT_LOG, JSON.generate(stray), 99, run.id)
    status = run.sync
    refute status["synced"]
    assert_includes status["error"], "#{path} history diverges"
    refute_includes status["error"], "Temper"
  end

  def test_cli_restore_from_sqlite_rebuilds_a_run_that_validates_with_events_in_recorded_order
    path = sqlite_path
    run = start(store: "mirrored", backend: "sqlite", database: path)
    execute(run)
    assert run.sync["synced"]
    restored = cli("restore", run.id, "--database", path, "--ticket", ticket["id"], "--destination", File.join(@tmp, "restored"))
    assert_equal "restored", restored["status"]
    assert_equal run.id, cli("status", restored["path"]).dig("graph", "run_id")
    sequence = Giraffe::Run.load(restored["path"]).events.map { |event| event["seq"] }
    assert_equal run.events.map { |event| event["seq"] }, sequence
    assert_equal sequence.sort.uniq, sequence
    assert_equal sequence, sqlite_events(path, run.id).map { |event| event["seq"] }
  end

  def test_cli_restore_refuses_a_sqlite_history_whose_stored_record_was_tampered_with
    path = sqlite_path
    run = start(store: "mirrored", backend: "sqlite", database: path)
    execute(run)
    assert run.sync["synced"]
    id, text = sqlite_select(path, "SELECT id, content FROM records WHERE run_id = ? AND kind = ? ORDER BY id LIMIT 1", run.id, PrGraph::Shapes::EVENT_LOG).first
    content = JSON.parse(text)
    content["events"][0]["seq"] += 100
    sqlite_exec(path, "UPDATE records SET content = ? WHERE id = ?", JSON.generate(content), id)
    destination = File.join(@tmp, "restored")
    refute_empty cli_failure("restore", run.id, "--database", path, "--ticket", ticket["id"], "--destination", destination)
    refute File.exist?(File.join(destination, "run.jsonl"))
  end

  def test_cli_restore_refuses_a_database_other_than_the_one_the_run_froze
    path = sqlite_path
    run = start(store: "mirrored", backend: "sqlite", database: path)
    assert run.sync["synced"]
    copy = File.join(@tmp, "copy.sqlite3")
    FileUtils.cp(path, copy)
    message = cli_failure("restore", run.id, "--database", copy, "--ticket", ticket["id"], "--destination", File.join(@tmp, "restored"))
    assert_includes message, "checkpoint identity mismatch"
  end

  def test_cli_restore_from_sqlite_refuses_a_checkpoint_frozen_on_temper
    path = sqlite_path
    run = start(store: "mirrored", backend: "sqlite", database: path)
    assert run.sync["synced"]
    id, text = sqlite_select(path, "SELECT id, content FROM records WHERE run_id = ? AND kind = ? ORDER BY id DESC LIMIT 1", run.id, PrGraph::Shapes::HARNESS).first
    state = JSON.parse(text)
    state["config"] = state["config"].except("backend", "database").merge("context" => "+test/runs")
    sqlite_exec(path, "UPDATE records SET content = ? WHERE id = ?", JSON.generate(state), id)
    message = cli_failure("restore", run.id, "--database", path, "--ticket", ticket["id"], "--destination", File.join(@tmp, "restored"))
    assert_includes message, "checkpoint identity mismatch"
  end

  def test_cli_restore_takes_exactly_one_of_context_and_database
    run = start(store: "mirrored")
    assert run.sync["synced"]
    common = [run.id, "--ticket", ticket["id"], "--destination", File.join(@tmp, "restored")]
    both = cli_failure("restore", *common, "--context", "+test/runs", "--database", sqlite_path)
    assert_match(/not both/, both)
    neither = cli_failure("restore", *common)
    assert_includes neither, "--context"
    assert_includes neither, "--database"
    refute File.exist?(File.join(@tmp, "restored"))
    refute File.exist?(sqlite_path)
  end

  # A restore says where to read from with exactly one of its two flags, and the refusal says which flags it takes.
  def test_a_home_is_named_by_exactly_one_of_a_context_and_a_database
    both = assert_raises(Giraffe::Error) { Giraffe::Backends::Home.from(context: "+test/runs", database: sqlite_path) }
    assert_equal "restore takes either --context REF or --database PATH, not both", both.message
    [{}, {context: nil, database: nil}].each do |nothing|
      neither = assert_raises(Giraffe::Error) { Giraffe::Backends::Home.from(**nothing) }
      assert_equal "restore needs --context REF or --database PATH", neither.message
    end
  end

  # The settings a home answers are what Backends.reader builds a backend from: a Temper context as given, and a SQLite
  # database as an absolute path, which is the form a run freezes it in.
  def test_a_home_answers_the_settings_its_backend_reader_is_built_from
    context = Giraffe::Backends::Home.from(context: "+test/runs").settings
    assert_equal({"backend" => "temper", "context" => "+test/runs"}, context)
    waits = []
    temper = Giraffe::Backends.reader(context, run_id: SecureRandom.uuid, ticket: ticket["id"],
                                               sleeper: ->(delay) { waits << delay })
    assert_instance_of Giraffe::Backends::Temper, temper
    assert_equal "+test/runs", temper.to_s
    ENV["FAKE_TEMPER_FAIL"] = "resource list"
    assert_raises(PrGraph::Store::Error) { temper.holds_run? }
    assert_equal [1, 5, 25], waits
    ENV.delete("FAKE_TEMPER_FAIL")
    database = Giraffe::Backends::Home.from(database: "data/runs.sqlite3").settings
    assert_equal %w[backend database], database.keys
    assert_equal "sqlite", database["backend"]
    assert File.absolute_path?(database["database"]), "#{database['database']} is not absolute"
    assert database["database"].end_with?("/data/runs.sqlite3")
    sqlite = Giraffe::Backends.reader(database, run_id: SecureRandom.uuid, ticket: ticket["id"])
    assert_instance_of Giraffe::Backends::Sqlite, sqlite
    assert_equal database["database"], sqlite.to_s
  end

  # A checkpoint belongs to the backend and context its configuration froze at start. A configuration from before `backend`
  # existed, or one that leaves it nil, froze Temper, and no configuration at all names no home.
  def test_a_temper_home_is_named_only_by_a_configuration_frozen_on_temper_with_the_same_context
    home = Giraffe::Backends::Home.from(context: "+test/runs")
    [{"backend" => "temper", "context" => "+test/runs"}, {"context" => "+test/runs"}, {"backend" => nil, "context" => "+test/runs"}].each do |frozen|
      assert home.named_by?(frozen), "#{frozen.inspect} should name the home"
    end
    [{"backend" => "temper", "context" => "+other/runs"}, {"backend" => "temper"}, {"backend" => "sqlite", "context" => "+test/runs"},
     {"backend" => "sqlite", "database" => sqlite_path}, {}, nil].each do |frozen|
      refute home.named_by?(frozen), "#{frozen.inspect} should not name the home"
    end
  end

  # A SQLite home is named only by a configuration frozen on SQLite with the same database file. One from before `backend`
  # existed froze Temper, so it never names a SQLite home, whatever else it holds.
  def test_a_sqlite_home_is_named_only_by_a_configuration_frozen_on_sqlite_with_the_same_database
    home = Giraffe::Backends::Home.from(database: sqlite_path)
    assert home.named_by?({"backend" => "sqlite", "database" => sqlite_path})
    [{"backend" => "sqlite", "database" => File.join(@tmp, "other.sqlite3")}, {"backend" => "sqlite"}, {"backend" => "temper", "database" => sqlite_path},
     {"database" => sqlite_path}, {"context" => "+test/runs"}, {}, nil].each do |frozen|
      refute home.named_by?(frozen), "#{frozen.inspect} should not name the home"
    end
  end

  def test_runs_frozen_on_temper_keep_syncing_to_temper_after_giraffe_json_is_edited_to_sqlite
    path = sqlite_path
    temper = start(store: "mirrored")
    older = Giraffe::Run.start(Giraffe::Config.new(config(store: "mirrored").data.except("backend")), ticket: ticket.merge("id" => "DEMO-2"))
    refute older.state["config"].key?("backend")
    edited = File.join(@tmp, "giraffe.json")
    File.write(edited, JSON.generate(config(store: "mirrored", backend: "sqlite", database: path).data))
    [temper, older].each do |started|
      loaded = Giraffe::Run.load(started.path)
      loaded.coordinator.start("TRIAGE")
      assert loaded.sync["synced"]
    end
    held = JSON.parse(File.read(ENV["FAKE_TEMPER_CONTEXT"]))["rows"].map { |row| row.dig("open_meta", "giraffe_run_id") }
    assert_equal [temper.id, older.id].sort, held.sort
    refute File.exist?(path), "a run started on Temper writes nothing to a SQLite file"
  end

  def sqlite_path = File.join(@tmp, "runs.sqlite3")

  # The events a run's event-log records hold, in the order they were committed.
  def sqlite_events(path, id)
    sqlite_select(path, "SELECT content FROM records WHERE run_id = ? AND kind = ? ORDER BY id", id, PrGraph::Shapes::EVENT_LOG)
      .flat_map { |row| JSON.parse(row.first).fetch("events") }
  end

  # The database is out of reach for the block, as when its disk is away, and back afterwards.
  def during_sqlite_outage(path)
    away = "#{path}.away"
    File.rename(path, away)
    Dir.mkdir(path)
    yield
  ensure
    Dir.rmdir(path) if File.directory?(path)
    File.rename(away, path) if File.exist?(away)
  end

  # Runs the CLI expecting it to refuse, and returns the error it printed.
  def cli_failure(*arguments)
    result = @command.capture([RbConfig.ruby, File.join(ROOT, "bin/giraffe"), *arguments], cwd: @tmp)
    refute_equal 0, result["status"]
    JSON.parse(result["stderr"]).fetch("error")
  end

  def sqlite_settings(path) = {"backend" => "sqlite", "database" => path}
  def sqlite_mirror(path, id) = Giraffe::Backends.mirror(sqlite_settings(path), run_id: id, ticket: ticket["id"])

  # Rows read straight from the file, the way a person with the sqlite3 gem would.
  def sqlite_select(path, sql, *binds)
    require "sqlite3"
    database = SQLite3::Database.new(path, readonly: true)
    database.execute(sql, binds)
  ensure
    database&.close
  end

  def sqlite_exec(path, sql, *binds)
    require "sqlite3"
    database = SQLite3::Database.new(path)
    database.execute(sql, binds)
  ensure
    database&.close
  end

  def test_a_mirror_never_waits_on_a_retry_but_a_reader_does
    ENV["FAKE_TEMPER_FAIL"] = "resource list"
    waited = {mirror: [], reader: []}
    mirror = Giraffe::Backends.mirror({"context" => "+test/runs"}, run_id: SecureRandom.uuid, ticket: ticket["id"])
    mirror.instance_variable_set(:@sleeper, ->(delay) { waited[:mirror] << delay })
    reader = Giraffe::Backends.reader({"context" => "+test/runs"}, run_id: SecureRandom.uuid, ticket: ticket["id"],
                                                                    sleeper: ->(delay) { waited[:reader] << delay })
    [mirror, reader].each { |backend| assert_raises(PrGraph::Store::Error) { backend.holds_run? } }
    assert_equal [], waited[:mirror]
    assert_equal [1, 5, 25], waited[:reader]
  end

  def test_backend_defaults_to_temper_and_nothing_else_is_accepted
    assert_equal "temper", config["backend"]
    assert_equal "sqlite", config(backend: "sqlite")["backend"]
    assert_match(/postgres/, assert_raises(Giraffe::Error) { config(backend: "postgres") }.message)
    assert_match(/backend must be temper or sqlite/, assert_raises(Giraffe::Error) { config(backend: nil) }.message)
  end

  def test_sqlite_database_defaults_into_runs_dir_and_a_relative_one_resolves_against_the_config_file
    assert_equal File.join(@tmp, "runs", "giraffe.sqlite3"), config(backend: "sqlite")["database"]
    folder = File.join(@tmp, "conf")
    FileUtils.mkdir_p(folder)
    file = File.join(folder, "giraffe.json")
    raw = config(backend: "sqlite", store: "mirrored").data.except("repo", "runs_dir", "profiles", "database")
    File.write(file, JSON.generate(raw.merge("repo" => @repo, "database" => "data/mine.sqlite3")))
    assert_equal File.join(folder, "data", "mine.sqlite3"), Giraffe::Config.load(file)["database"]
  end

  def test_each_backend_refuses_the_key_it_does_not_read_and_sqlite_mirrored_needs_no_context
    assert_match(/database.*temper/, assert_raises(Giraffe::Error) { config(database: "x.sqlite3") }.message)
    assert_match(/database.*temper/, assert_raises(Giraffe::Error) { config(backend: "temper", database: "x.sqlite3") }.message)
    assert_match(/context.*sqlite/, assert_raises(Giraffe::Error) { config(backend: "sqlite", context: "+test/runs") }.message)
    assert_equal "mirrored", config(backend: "sqlite", store: "mirrored")["store"]
  end

  def test_configs_without_a_backend_or_naming_temper_are_accepted_as_before
    assert_match(/context is required/, assert_raises(Giraffe::Error) { config(store: "mirrored", context: nil) }.message)
    [{}, {"backend" => "temper"}].each do |named|
      data = config.data.except("backend").merge(named)
      assert_equal "local", Giraffe::Config.new(data)["store"], "a context with the local store is accepted"
      assert_equal "mirrored", Giraffe::Config.new(data.merge("store" => "mirrored"))["store"]
    end
  end

  def test_run_started_without_a_backend_still_loads_and_mirrors_to_temper
    older = Giraffe::Config.new(config(store: "mirrored").data.except("backend"))
    run = Giraffe::Run.start(older, ticket: ticket)
    refute run.state["config"].key?("backend")
    assert Giraffe::Run.load(run.path).sync["synced"]
    held = JSON.parse(File.read(ENV["FAKE_TEMPER_CONTEXT"]))["rows"].map { |row| row.dig("open_meta", "giraffe_run_id") }
    assert_equal [run.id], held
  end

  # --- GIR-76: local or Temper storage, structured sync failures, host-path scrubbing, and inspecting a restored run ---

  def temper_calls = File.exist?(ENV["FAKE_TEMPER_LOG"]) ? File.readlines(ENV["FAKE_TEMPER_LOG"]).length : 0
  def held_artifacts = JSON.parse(File.read(ENV["FAKE_TEMPER_CONTEXT"])).fetch("artifacts")

  def artifact_digests(path)
    File.readlines(Giraffe::LocalStore.sibling(path, ".artifacts.jsonl")).map { |line| JSON.parse(line) }
      .select { |row| row["e"] == "artifact" }.to_h { |row| [row["artifact_id"], row["content_sha256"]] }
  end

  def integrities(node)
    case node
    when Hash then node.flat_map { |key, inner| key == "integrity" && inner.is_a?(Hash) ? [inner] : integrities(inner) }
    when Array then node.flat_map { |inner| integrities(inner) }
    else []
    end
  end

  def read_run(root, id) = Giraffe::Observer.new(root).read(id).fetch("run")

  def test_a_local_run_makes_no_temper_call_and_needs_no_login
    ENV["PR_GRAPH_TEMPER_BIN"] = "/not/installed"
    %w[TEMPER_TOKEN TEMPER_API_KEY].each { |name| ENV.delete(name) }
    run = start
    execute(run)
    assert_equal "draft_pr", run.state["status"]
    assert_equal({"mode" => "local", "synced" => false}, run.sync)
    assert_equal 0, temper_calls
    assert_empty held_artifacts
    assert_equal "local", read_run(File.join(@tmp, "runs"), run.id).dig("storage", "backend")
    assert_equal "This machine", read_run(File.join(@tmp, "runs"), run.id).dig("storage", "destination")
  end

  def test_an_old_sqlite_run_and_an_old_run_without_a_backend_still_load_and_run_after_giraffe_json_changes
    path = sqlite_path
    sqlite = start(store: "mirrored", backend: "sqlite", database: path)
    older = Giraffe::Run.start(Giraffe::Config.new(config(store: "mirrored").data.except("backend")), ticket: ticket.merge("id" => "DEMO-2"))
    refute older.state["config"].key?("backend")
    File.write(File.join(@tmp, "giraffe.json"), JSON.generate(config(store: "local").data))
    loaded = Giraffe::Run.load(sqlite.path)
    execute(loaded)
    assert loaded.sync["synced"]
    assert_equal "sqlite", loaded.state.dig("config", "backend")
    assert Giraffe::Run.load(older.path).sync["synced"]
    assert_equal [older.id], JSON.parse(File.read(ENV["FAKE_TEMPER_CONTEXT"]))["rows"].map { |row| row.dig("open_meta", "giraffe_run_id") }
  end

  def test_existing_local_runs_are_unaffected_by_later_storage_configuration
    run = start
    execute(run)
    before = [run.state, run.events, artifact_digests(run.path), File.read(run.path)]
    File.write(File.join(@tmp, "giraffe.json"), JSON.generate(config(store: "mirrored", context: "+other/runs").data))
    loaded = Giraffe::Run.load(run.path)
    assert_equal "local", loaded.state.dig("config", "store")
    assert_equal({"mode" => "local", "synced" => false}, loaded.sync)
    assert_equal before, [loaded.state, loaded.events, artifact_digests(loaded.path), File.read(loaded.path)]
    assert_equal 0, temper_calls
    assert_equal "draft_pr", read_run(File.join(@tmp, "runs"), run.id)["status"]
  end

  def test_missing_context_and_denied_access_get_distinct_codes_and_never_record_credentials
    secret = "s3cretvalue12345"
    {"missing_context" => "context +test/runs not found",
     "access_denied" => "403 forbidden token=#{secret} Authorization: Bearer #{secret}"}.each do |code, message|
      ENV["FAKE_TEMPER_FAIL"] = "resource"
      ENV["FAKE_TEMPER_MESSAGE"] = message
      run = Giraffe::Run.start(config(store: "mirrored"), ticket: ticket.merge("id" => "DEMO-#{code}"))
      status = run.sync
      refute status["synced"]
      assert_equal code, status["code"]
      refute_includes JSON.generate(status), secret
      observed = read_run(File.join(@tmp, "runs"), run.id)
      assert_equal code, observed.dig("storage", "error_code")
      assert observed.dig("storage", "failed")
      refute_equal "synced", observed.dig("storage", "synced")
      assert_empty Dir[File.join(run.directory, "**", "*")].select { |file| File.file?(file) && File.read(file).include?(secret) }
    end
  end

  def test_an_interrupted_sync_is_visible_and_a_retry_resumes_without_duplicates
    run = start(store: "mirrored")
    assert run.sync["synced"]
    ENV["FAKE_TEMPER_FAIL"] = PrGraph::Shapes::HARNESS
    execute(run)
    refute run.sync["synced"]
    assert_equal "incomplete_sync", run.store.sync_status["code"]
    observed = read_run(File.join(@tmp, "runs"), run.id)
    assert observed.dig("storage", "failed")
    assert_equal "incomplete_sync", observed.dig("storage", "error_code")
    partial = held_artifacts.length
    assert_operator partial, :>, 0, "records written before the interruption stay in Temper"
    ENV.delete("FAKE_TEMPER_FAIL")
    assert run.sync["synced"]
    complete = held_artifacts
    assert_operator complete.length, :>, partial
    2.times { assert run.sync["synced"] }
    assert_equal complete, held_artifacts, "repeated retries add no record"
    assert_equal run.events.length, remote_of(run).read_records(PrGraph::Shapes::EVENT_LOG).flat_map { |row| row["events"] }.length
    assert_equal 1, remote_of(run).read_records(PrGraph::Shapes::HARNESS).count { |row| row["revision"] == run.state["revision"] }
  end

  def test_editing_giraffe_json_never_redirects_or_blocks_a_retry
    run = start(store: "mirrored")
    File.write(File.join(@repo, "giraffe.json"), JSON.generate(config(store: "mirrored", context: "+other/runs").data.slice("store", "backend", "context")))
    assert Giraffe::Run.load(run.path).sync["synced"], "the frozen context still accepts the run"
    assert run.sync["synced"]
  end

  def test_a_store_pointed_at_another_context_or_mutated_revision_is_refused_before_writing
    run = start(store: "mirrored")
    named = ->(context) { Struct.new(:settings).new({"backend" => "temper", "context" => context}) }
    other = named.call("+other/runs")
    guard = Giraffe::CurrentDestination.for_run(run.path, run.id, other, run.state["config"])
    refute guard.call
    assert Giraffe::CurrentDestination.for_run(run.path, run.id, named.call(run.state.dig("config", "context")), run.state["config"]).call
    calls = temper_calls
    store = Giraffe::LocalStore.new(path: run.path, run_id: run.id, backend: other, guard: guard)
    status = store.sync(run.state)
    refute status["synced"]
    assert_equal "incomplete_sync", status["code"]
    assert_match(/does not match the backend and context frozen at run start/, status["error"])
    assert_equal calls, temper_calls, "the refused retry made no Temper request"

    # Even if a later state revision attempts to change context, Run.load checks revision 1 and refuses before writing.
    mutated = run.state.merge("revision" => run.state["revision"] + 1, "config" => run.state["config"].merge("context" => "+other/runs"))
    File.open(Giraffe::LocalStore.sibling(run.path, ".state.jsonl"), "a") { |f| f.puts(JSON.generate(mutated)) }
    calls_before = temper_calls
    reloaded_status = Giraffe::Run.load(run.path).sync
    refute reloaded_status["synced"]
    assert_equal "incomplete_sync", reloaded_status["code"]
    assert_match(/does not match the backend and context frozen at run start/, reloaded_status["error"])
    assert_equal calls_before, temper_calls, "mutated revision must never write to another context"
  end

  def test_a_teammate_restores_the_run_without_the_original_paths_and_digests_match
    run = start(store: "mirrored")
    execute(run)
    assert run.sync["synced"]
    mirrored_raw = File.read(ENV["FAKE_TEMPER_CONTEXT"])
    refute_includes mirrored_raw, @tmp, "no host temp paths should leak into mirrored Temper records"
    refute_includes mirrored_raw, @repo, "no host repo paths should leak into mirrored Temper records"
    original = {digests: artifact_digests(run.path), revision: run.state["revision"], status: run.state["status"],
                workflow: run.workflow, events: run.events.map { |event| event["seq"] },
                candidate: read_run(File.join(@tmp, "runs"), run.id)["candidate_sha"]}
    refute_empty original[:digests]
    FileUtils.rm_rf([run.directory, @repo])
    root = File.join(@tmp, "second")
    restored = cli("restore", run.id, "--context", "+test/runs", "--ticket", ticket["id"], "--destination", File.join(root, run.id))
    assert_equal "restored", restored["status"]
    assert_equal original[:digests], artifact_digests(restored["path"])
    assert_equal original[:revision], restored["revision"]
    observed = read_run(root, run.id)
    assert_equal original[:status], observed["status"]
    assert_equal original[:candidate], observed["candidate_sha"]
    assert_equal "unavailable", observed.dig("inspection", "repository")
    assert_equal "unavailable", observed.dig("inspection", "worktree")
    refute_empty integrities(observed)
    assert integrities(observed).all? { |verdict| verdict["state"] == "verified" && verdict["run_id"] == run.id }
    refute_match(/#{Regexp.escape(@repo)}/, JSON.generate(observed))
    assert Giraffe::Run.inspected?(restored["path"])
  end

  def test_recovery_after_an_interrupted_sync_restores_what_the_original_run_held
    run = start(store: "mirrored")
    ENV["FAKE_TEMPER_FAIL"] = "data-artifact commit"
    execute(run)
    refute run.sync["synced"]
    ENV.delete("FAKE_TEMPER_FAIL")
    assert run.sync["synced"]
    digests = artifact_digests(run.path)
    restored = cli("restore", run.id, "--context", "+test/runs", "--ticket", ticket["id"], "--destination", File.join(@tmp, "second", run.id))
    assert_equal digests, artifact_digests(restored["path"])
    assert_equal run.state["revision"], restored["revision"]
    assert_equal run.events.map { |event| event["seq"] }, Giraffe::LocalStore.new(path: restored["path"], run_id: run.id).event_log.read(restored["path"]).map { |event| event["seq"] }
  end

  def test_a_tampered_or_missing_artifact_is_refused_on_restore_and_flagged_per_artifact_when_read
    run = start(store: "mirrored")
    execute(run)
    assert run.sync["synced"]
    data = JSON.parse(File.read(ENV["FAKE_TEMPER_CONTEXT"]))
    held = data["artifacts"].find { |artifact| artifact["content"].is_a?(Hash) && artifact["content"]["content"].is_a?(String) }
    held["content"]["content"] += "tampered"
    File.write(ENV["FAKE_TEMPER_CONTEXT"], JSON.generate(data))
    destination = File.join(@tmp, "second", run.id)
    refute_empty cli_failure("restore", run.id, "--context", "+test/runs", "--ticket", ticket["id"], "--destination", destination)
    assert_empty Dir.glob(File.join(destination, "**", "*")).select { |file| File.file?(file) }, "nothing is written for a mismatched artifact"

    # Per-artifact observation: tampering one blob and deleting another must NOT wipe out nodes or crash Observer.
    rows = File.readlines(Giraffe::LocalStore.sibling(run.path, ".artifacts.jsonl")).map { |line| JSON.parse(line) }.select { |entry| entry["e"] == "artifact" }
    tampered_row, missing_row, intact_row = rows[0], rows[1], rows[2]
    File.open(File.join(run.directory, tampered_row["content_ref"]), "a") { |file| file.write("tampered") }
    File.delete(File.join(run.directory, missing_row["content_ref"]))
    observed = read_run(File.join(@tmp, "runs"), run.id)
    refute_empty observed["nodes"]
    all_artifacts = observed["nodes"].flat_map { |node| node["artifacts"] }.to_h { |item| [item["artifact_id"], item] }
    assert_equal "mismatch", all_artifacts.fetch(tampered_row["artifact_id"]).dig("integrity", "state")
    assert all_artifacts.fetch(tampered_row["artifact_id"]).dig("integrity", "actual_sha256")
    assert_equal false, all_artifacts.fetch(tampered_row["artifact_id"])["preview_available"]
    assert_equal "missing", all_artifacts.fetch(missing_row["artifact_id"]).dig("integrity", "state")
    assert_equal false, all_artifacts.fetch(missing_row["artifact_id"])["preview_available"]
    assert_equal "verified", all_artifacts.fetch(intact_row["artifact_id"]).dig("integrity", "state")

    # Explicit read remains strict for tampered and missing blobs, while intact blobs remain readable.
    reader = Giraffe::Observer::Artifact.new(File.join(@tmp, "runs"))
    assert_raises(Giraffe::Observer::Artifact::Unavailable) { reader.read(run.id, artifact_id: tampered_row["artifact_id"]) }
    assert_raises(Giraffe::Observer::Artifact::Unavailable) { reader.read(run.id, artifact_id: missing_row["artifact_id"]) }
    assert_equal intact_row["artifact_id"], reader.read(run.id, artifact_id: intact_row["artifact_id"])["artifact_id"]
  end

  def test_a_run_from_another_context_cannot_be_restored
    run = start(store: "mirrored")
    execute(run)
    assert run.sync["synced"]
    destination = File.join(@tmp, "second", run.id)
    refute_empty cli_failure("restore", run.id, "--context", "+other/runs", "--ticket", ticket["id"], "--destination", destination)
    refute File.exist?(File.join(destination, "run.jsonl"))
    data = JSON.parse(File.read(ENV["FAKE_TEMPER_CONTEXT"]))
    data["rows"].each { |row| row["open_meta"]["giraffe_run_id"] = SecureRandom.uuid }
    File.write(ENV["FAKE_TEMPER_CONTEXT"], JSON.generate(data))
    refute_empty cli_failure("restore", run.id, "--context", "+test/runs", "--ticket", ticket["id"], "--destination", destination)
    refute File.exist?(File.join(destination, "run.jsonl"))
  end

  def test_upgrading_a_pre_scrub_mirror_reconciles_legacy_manifests_and_checkpoints
    run = start(store: "mirrored")
    execute(run)
    assert run.sync["synced"]

    # Simulate a pre-PR mirror that stored unsanitized coordinator manifests and an unsanitized checkpoint.
    raw_manifests = Dir.glob(Giraffe::LocalStore.sibling(run.path, ".coordinator/*.json")).sort
                       .to_h { |file| [File.basename(file), File.read(file)] }
    assert raw_manifests.values.any? { |text| text.include?(run.directory) }, "local coordinator leases hold real worktree paths"
    data = JSON.parse(File.read(ENV["FAKE_TEMPER_CONTEXT"]))
    data["artifacts"].each do |entry|
      if entry["content"].is_a?(Hash) && raw_manifests.key?(entry["content"]["name"])
        entry["content"]["text"] = raw_manifests.fetch(entry["content"]["name"])
      elsif entry["content"].is_a?(Hash) && entry["content"]["run_id"] == run.id && entry["content"].dig("runtime", "sync_checkpoint")
        checkpoint = entry["content"]["runtime"]["sync_checkpoint"].merge("manifests" => raw_manifests.transform_values { |t| Digest::SHA256.hexdigest(t) })
        entry["content"] = run.state.merge("runtime" => run.state.fetch("runtime").merge("sync_checkpoint" => checkpoint))
      end
    end
    File.write(ENV["FAKE_TEMPER_CONTEXT"], JSON.generate(data))
    before_checkpoints = remote_of(run).read_records(PrGraph::Shapes::HARNESS).length

    # Retrying sync at the same revision accepts legacy records without appending a competing checkpoint.
    assert run.sync["synced"]
    assert_equal before_checkpoints, remote_of(run).read_records(PrGraph::Shapes::HARNESS).length

    # Advancing the run publishes a new checkpoint referencing the legacy remote manifest digests and restores cleanly.
    run.update(status: "paused")
    assert run.sync["synced"]
    assert_equal before_checkpoints + 1, remote_of(run).read_records(PrGraph::Shapes::HARNESS).length
    restored = cli("restore", run.id, "--context", "+test/runs", "--ticket", ticket["id"], "--destination", File.join(@tmp, "upgraded", run.id))
    assert_equal "restored", restored["status"]
    assert_equal run.state["revision"], restored["revision"]

    # A remote manifest altered in a non-path field is still rejected as a conflict.
    data = JSON.parse(File.read(ENV["FAKE_TEMPER_CONTEXT"]))
    lease_entry = data["artifacts"].find { |entry| entry["content"].is_a?(Hash) && entry["content"]["name"]&.end_with?(".lease.json") }
    tampered = JSON.parse(lease_entry["content"]["text"]).merge("authority" => "tampered")
    lease_entry["content"]["text"] = "#{JSON.pretty_generate(tampered)}\n"
    File.write(ENV["FAKE_TEMPER_CONTEXT"], JSON.generate(data))
    conflict = run.sync
    refute conflict["synced"]
    assert_match(/different coordinator manifest/, conflict["error"])
  end

  def test_verifier_that_changes_tracked_file_cannot_publish
    checks = Object.new
    calls = 0
    checks.define_singleton_method(:run) do |cwd, commands:, **_|
      return [] if commands == []
      calls += 1
      File.write(File.join(cwd, "app.rb"), "puts 'tampered'\n") if calls == 2
      [{"command" => ["check"], "exit_code" => 0, "excerpt" => "ok"}]
    end
    run = start
    error = assert_raises(Giraffe::Error) { execute(run, script, checks: checks) }
    assert_match(/read-only step/, error.message)
    assert_empty @github.calls
  end

  def test_interrupted_writer_keeps_dirty_work_and_stops_on_resume
    run = start
    data = script
    data["build"] = [lambda { |request| File.write(File.join(request[:cwd], "app.rb"), "unfinished"); raise Giraffe::Error, "interrupted" }]
    assert_raises(Giraffe::Error) { execute(run, data) }
    resumed = Giraffe::Run.load(run.path)
    assert_raises(Giraffe::Error) { execute(resumed) }
    assert_empty @runner.calls
    assert_equal "unfinished", File.read(File.join(run.directory, "worktree/app.rb"))
  end

  def test_live_temper_updates_before_step_completion
    run = start(store: "mirrored")
    remote = remote_of(run)
    events = remote.read_records(PrGraph::Shapes::EVENT_LOG).flat_map { |row| row["events"] }
    assert_equal "run_start", events.first["e"]
    run.coordinator.start("TRIAGE")
    events = remote.read_records(PrGraph::Shapes::EVENT_LOG).flat_map { |row| row["events"] }
    assert_equal "start", events.last["phase"], "node start must reach Temper while the attempt is open"
    assert remote.read_records("giraffe-harness-live").any?
    assert_empty remote.read_records(PrGraph::Shapes::HARNESS), "live progress is separate from complete recovery checkpoints"
  end

  def test_temper_outage_preserves_local_run_then_syncs_without_duplicates
    ENV["FAKE_TEMPER_FAIL"] = "resource"
    run = start(store: "mirrored")
    assert_equal "run_start", run.events.first["e"]
    refute run.sync["synced"]
    remote_of(run)
    assert_raises(PrGraph::Store::Error) { @remote_backend.holds_run? }
    assert_equal [1, 5, 25], @remote_waits
    ENV.delete("FAKE_TEMPER_FAIL")
    assert run.sync["synced"]
    assert run.sync["synced"]
    remote = remote_of(run)
    assert_equal 1, remote.read_records(PrGraph::Shapes::EVENT_LOG).length
    assert_equal 1, remote.read_records(PrGraph::Shapes::HARNESS).length
  end

  def test_command_deadline_covers_descendants_holding_pipes
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_raises(Giraffe::Error) do
      @command.capture([RbConfig.ruby, "-e", "fork { sleep 10 }; exit!"], cwd: @tmp, timeout: 0.2)
    end
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - start, :<, 3
  end
  def test_mirrored_run_restores_only_last_complete_checkpoint
    run = start(store: "mirrored")
    assert run.sync["synced"]
    run.coordinator.start("TRIAGE")
    remote = remote_of(run)
    target = File.join(@tmp, "restored/run.jsonl")
    remote.hydrate(target)
    events = PrGraph::EventLog.new.read(target)
    assert_equal 1, events.length, "live in-flight start is visible remotely but outside the recovery checkpoint"
    assert_equal "run_start", events.first["e"]
  end

  def test_local_run_has_no_temper_dependency
    ENV["PR_GRAPH_TEMPER_BIN"] = "/not/installed"
    run = start
    execute(run)
    assert_equal "draft_pr", run.state["status"]
    refute File.exist?(ENV["FAKE_TEMPER_LOG"])
  end

  MUTATION = "diff --git a/app.rb b/app.rb\n--- a/app.rb\n+++ b/app.rb\n@@ -1 +1 @@\n-def greeting(name); \"Hello \" + name; end\n+def greeting(name); \"hello \" + name; end\n"

  # A reported defect in app.rb, with a script that reproduces it, fixes it and audits its regression spec.
  def bug_script
    File.write(File.join(@repo, "app.rb"), 'def greeting(name); "hello " + name; end' + "\n")
    @git.commit(@repo, message: "starting defect")
    @git.call(@repo, "push", "origin", "main")
    data = script
    data["triage"][0]["bug"] = true
    data["plan"][0]["implementation_plan"]["steps"][0]["evidence"] << {
      "role" => "observed_behavior", "kind" => "reproduction", "ref" => "repro_report", "claim" => "Greeting has wrong case"}
    data["reproduce"] = [{"questions" => [], "source" => 'load File.join(Dir.pwd, "app.rb"); abort "wrong greeting" unless greeting("Ada") == "Hello Ada"',
      "steps" => ["Greet Ada"], "expected" => "Hello Ada", "observed" => "hello Ada", "code_path" => ["app.rb:1"],
      "clause_ids" => [clauses[0]], "expected_exit" => 1, "expected_output" => "wrong greeting", "regression_spec" => "test/greeting_test.rb"}]
    data["build"][0]["writes"] = {
      "app.rb" => 'def greeting(name); "Hello " + name; end' + "\n",
      "test/greeting_test.rb" => 'require_relative "../app"; abort "wrong greeting" unless greeting("Ada") == "Hello Ada"' + "\n"}
    data["spec_audit"] = [{"questions" => [], "specs" => [{"ref" => "test/greeting_test.rb:1", "behavior" => "Requested greeting keeps the name",
      "classes" => [], "patch" => MUTATION}]}]
    data
  end

  def start_bug(**overrides) = start(**{checks: [[RbConfig.ruby, "test/greeting_test.rb"]], spec_command: [RbConfig.ruby, "{spec}"]}, **overrides)
  def new_file_patch(path) = "diff --git a/#{path} b/#{path}\nnew file mode 100644\n--- /dev/null\n+++ b/#{path}\n@@ -0,0 +1 @@\n+abort 'boom'\n"
  def copy(value) = Marshal.load(Marshal.dump(value))
  def refusal_in(call) = JSON.parse(call[:prompt].lines.last)["previous_output_refused_because"]
  def verification_of(run)
    record = run.coordinator.snapshot["artifacts"].find { |row| row["family"] == "verification" && row["status"] == "current" }
    JSON.parse(File.read(File.join(run.directory, record["content_ref"])))
  end

  # A refused output stays billed, is asked again once with the refusal reason, and succeeds without pausing.
  def assert_resume_asks_again(role, data, refused, reason, **overrides)
    data[role] = [{"output" => refused, "cost_usd" => 0.25}, data.fetch(role).first]
    runner = Giraffe::Runners::Scripted.new(data)
    run = data.key?("reproduce") ? start_bug(**overrides) : start(**overrides)
    execute(run, runner)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 0.25, spent(run)
    asked = runner.calls.select { |call| call[:step] == role }
    assert_equal 2, asked.length
    assert_nil refusal_in(asked.first)
    assert_match(reason, refusal_in(asked.last))
    run
  end

  def assert_mutation_refused(patch, reason = /existing production source only/)
    data = bug_script
    refused = copy(data["spec_audit"][0])
    refused["specs"][0]["patch"] = patch
    assert_resume_asks_again("spec_audit", data, refused, reason)
  end

  # Each invocation retries a refusal once, so two refusals pause on the second reason and an odd final refusal
  # retries straight into the accepted output on resume.
  def assert_refused_in_turn(role, data, refusals)
    good = data.fetch(role).first
    data[role] = refusals.map { |output, _reason| {"output" => output, "cost_usd" => 0.25} } << good
    runner = Giraffe::Runners::Scripted.new(data)
    run = start_bug
    refusals.each_slice(2) do |pair|
      if pair.size == 2
        assert_match(pair.last.last, assert_raises(Giraffe::InvalidOutput) { execute(run, runner) }.message)
      else
        execute(run, runner)
      end
    end
    execute(run, runner) unless run.state["status"] == "draft_pr"
    assert_equal "draft_pr", run.state["status"]
    asked = runner.calls.select { |call| call[:step] == role }
    assert_equal refusals.size + 1, asked.length
    assert_nil refusal_in(asked.first)
    refusals.each_with_index { |(_output, reason), idx| assert_match(reason, refusal_in(asked[idx + 1])) }
  end

  def test_regression_spec_that_cannot_be_a_file_the_candidate_commits_is_refused
    FileUtils.mkdir_p(File.join(@repo, "lib"))
    File.write(File.join(@repo, "lib/x.rb"), "X = 1\n")
    File.write(File.join(@repo, ".gitignore"), "generated/\n")
    data = bug_script
    reproduce = data["reproduce"][0]
    assert_refused_in_turn("reproduce", data, [
      [reproduce.merge("regression_spec" => "test/greeting_test.rb:1"), /must be a file path/],
      [reproduce.merge("regression_spec" => "test/a b_test.rb"), /must be a file path/],
      [reproduce.merge("regression_spec" => "test/"), /must be a file path/],
      [reproduce.merge("regression_spec" => "lib"), /not a directory/],
      [reproduce.merge("regression_spec" => "../outside_test.rb"), /invalid relative proof path/],
      [reproduce.merge("regression_spec" => "generated/greeting_test.rb"), /gitignored/]
    ])
  end

  def test_spec_audit_must_cite_a_line_of_a_changed_spec
    data = bug_script
    citing = lambda do |ref|
      audit = copy(data["spec_audit"][0])
      audit["specs"][0]["ref"] = ref
      [audit, ref.start_with?("app.rb") ? /did not add or change: app\.rb/ : /real changed spec and line/]
    end
    assert_refused_in_turn("spec_audit", data, %w[test/greeting_test.rb:99 test/greeting_test.rb:0 app.rb:1].map(&citing))
  end

  # The last line of a one-line spec is a real line; the one after it is not, and the refusal names the ref it got.
  def test_spec_audit_citing_the_line_after_a_specs_last_is_refused_naming_the_ref
    data = bug_script
    refused = copy(data["spec_audit"][0])
    refused["specs"][0]["ref"] = "test/greeting_test.rb:2"
    assert_resume_asks_again("spec_audit", data, refused, %r{\Aspec audit must cite a real changed spec and line: test/greeting_test\.rb:2\z})
  end

  # A spec the candidate committed as a link has lines nobody can cite: where the link leads is not the candidate's.
  def test_spec_audit_citing_a_spec_the_candidate_committed_as_a_link_is_refused
    data = bug_script
    entry = data["build"][0]
    data["build"][0] = lambda do |request|
      FileUtils.mkdir_p(File.join(request[:cwd], "test"))
      File.symlink("../app.rb", File.join(request[:cwd], "test/linked_test.rb"))
      entry
    end
    audit = data["spec_audit"][0]
    audit["specs"].unshift(audit["specs"][0].merge("ref" => "test/linked_test.rb:1"))
    data["spec_audit"] = [audit, copy(audit)]
    error = assert_raises(Giraffe::InvalidOutput) { execute(start_bug, data) }
    assert_equal "proof file is missing or a symlink: test/linked_test.rb", error.message
  end

  # The spec prints how it was run, so the evidence shows which form of the command each proof used.
  def test_a_mutation_is_proved_by_the_spec_at_its_line_and_the_regression_by_the_whole_file
    data = bug_script
    spec = data["build"][0]["writes"]["test/greeting_test.rb"]
    data["build"][0]["writes"]["test/greeting_test.rb"] = %(puts "argv=\#{ARGV.join(',')}"\n) + spec
    run = start_bug(spec_command: [RbConfig.ruby, "{spec}", "--line={line}"])
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    proof = verification_of(run)
    assert_equal [RbConfig.ruby, "test/greeting_test.rb", "--line=1"], proof.dig("mutation_proofs", 0, "command")
    assert_equal "argv=--line=1\nwrong greeting\n", proof.dig("mutation_proofs", 0, "excerpt")
    assert_equal "argv=\nwrong greeting\n", proof.dig("regression", "base", "excerpt")
    assert_equal "argv=\n", proof.dig("regression", "candidate", "excerpt")
  end

  # The model is told which specs changed and may only read; what the audit records is the evidence a draft keeps.
  def test_the_spec_audit_is_asked_about_the_changed_specs_and_records_the_mutation_it_proved
    data = bug_script
    data["spec_audit"][0]["specs"][0]["classes"] = ["passes_without_change"]
    run = start_bug
    execute(run, data)
    asked = calls_to("spec_audit")
    assert_equal 1, asked.length
    refute asked.first[:writable]
    assert_equal File.join(run.directory, "worktree"), asked.first[:cwd]
    inputs = JSON.parse(asked.first[:prompt].lines.last).fetch("inputs")
    assert_equal %w[ticket test_plan diff changed_specs], inputs.keys
    assert_equal ["test/greeting_test.rb"], inputs["changed_specs"]
    assert_equal clauses, inputs["test_plan"]["coverage"].map { |row| row["outcome_id"] }
    assert_includes inputs["diff"], "+++ b/test/greeting_test.rb"
    proof = verification_of(run)
    assert_equal %w[candidate_sha checks ac_audit screens spec_audit mutation_proofs regression failures reason], proof.keys
    assert_recorded_spec_audit(proof, run, [{"ref" => "test/greeting_test.rb:1", "behavior" => "Requested greeting keeps the name", "classes" => [],
                                             "mutation" => {"change" => MUTATION, "result" => "fail"}}])
    assert_equal %w[command label exit_code excerpt result ref], proof["mutation_proofs"].first.keys
    assert_equal [[RbConfig.ruby, "test/greeting_test.rb"], 1, "test/greeting_test.rb:1"], proof["mutation_proofs"].first.values_at("command", "exit_code", "ref")
  end

  def assert_recorded_spec_audit(proof, run, specs)
    section = proof.fetch("spec_audit")
    assert_equal %w[candidate_sha base_sha specs], section.keys
    assert_equal [proof["candidate_sha"], run.state.dig("runtime", "base_sha")], section.values_at("candidate_sha", "base_sha")
    assert_equal specs, section["specs"]
    assert_equal [%w[ref behavior classes mutation]] * specs.length, section["specs"].map(&:keys)
    assert_equal [%w[change result]] * specs.length, section["specs"].map { |spec| spec["mutation"].keys }
  end

  # A candidate that changes no spec owes no audit, and the record says so rather than leaving the section out.
  def test_a_candidate_that_changes_no_spec_is_audited_for_none_and_proves_nothing
    run = start
    execute(run)
    assert_empty calls_to("spec_audit")
    proof = verification_of(run)
    assert_equal %w[candidate_sha checks ac_audit screens spec_audit mutation_proofs failures reason], proof.keys
    assert_recorded_spec_audit(proof, run, [])
    assert_equal [], proof["mutation_proofs"]
  end

  # One spec pins the greeting and one does not: the survivor is the one the evidence and the red reason name.
  def test_each_proof_is_reported_for_the_spec_it_was_run_for
    data = bug_script
    pinning = data["build"][0]["writes"]["test/greeting_test.rb"]
    data["build"][0]["writes"]["test/other_test.rb"] = "exit 0\n"
    with_fix_rounds(data, 1, "test/other_test.rb" => pinning)
    both = copy(data["spec_audit"][0])
    both["specs"] << both["specs"][0].merge("ref" => "test/other_test.rb:1")
    data["spec_audit"] = [both, both]
    run = start_bug
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    red = run.state.dig("runtime", "verification_feedback")
    assert_equal [%w[test/greeting_test.rb:1 fail], %w[test/other_test.rb:1 pass]], red.dig("spec_audit", "specs").map { |spec| [spec["ref"], spec.dig("mutation", "result")] }
    assert_match %r{test/other_test\.rb:1 \(passes_without_change\)}, red["reason"]
    refute_includes red["reason"], "greeting_test"
    green = verification_of(run)
    assert_equal [%w[test/greeting_test.rb:1 fail], %w[test/other_test.rb:1 fail]], green.dig("spec_audit", "specs").map { |spec| [spec["ref"], spec.dig("mutation", "result")] }
    assert_equal [[RbConfig.ruby, "test/greeting_test.rb"], [RbConfig.ruby, "test/other_test.rb"]], green["mutation_proofs"].map { |row| row["command"] }
  end

  def test_refused_triage_is_asked_again_on_resume
    refused = triage
    refused["outcome_register"]["negative_face"][0]["id"] = clauses[0]
    assert_resume_asks_again("triage", script, refused, /duplicate id/)
  end

  def test_output_the_schema_refuses_is_asked_again_on_resume
    assert_resume_asks_again("triage", script, {"questions" => [], "summary" => "thin"}, /missing required properties: outcome_register/)
  end

  def test_output_carrying_a_secret_is_asked_again_on_resume
    leaky = triage
    leaky["summary"] = "Found token ghp_#{'a' * 36} in fixtures"
    assert_resume_asks_again("triage", script, leaky, /secret pattern/)
  end

  def test_probe_that_does_not_reproduce_is_asked_again_on_resume
    data = bug_script
    assert_resume_asks_again("reproduce", data, data["reproduce"][0].merge("expected_exit" => 7),
                             /could not reproduce.*expected exit 7.*got exit 1.*wrong greeting/)
  end

  def test_probe_that_exits_as_said_but_prints_something_else_is_asked_again_on_resume
    data = bug_script
    assert_resume_asks_again("reproduce", data, data["reproduce"][0].merge("expected_output" => "something else"),
                             /\Athe harness could not reproduce the reported base behavior: expected exit 1 and output containing something else, got exit 1: wrong greeting\z/)
  end

  def test_a_regression_spec_wrong_in_two_ways_is_refused_for_the_first_of_them
    FileUtils.mkdir_p(File.join(@repo, "a b"))
    File.write(File.join(@repo, "a b/helper.rb"), "")
    File.write(File.join(@repo, ".gitignore"), "generated/\n")
    data = bug_script
    output = data["investigate"][1]
    # Git ignores what a model leaves in the ignored directory, so the worktree stays as clean as it was made.
    data["investigate"][0] = lambda do |request|
      FileUtils.mkdir_p(File.join(request[:cwd], "generated"))
      File.write(File.join(request[:cwd], "generated/helper.rb"), "")
      output
    end
    reproduce = data["reproduce"][0]
    assert_refused_in_turn("reproduce", data, [
      [reproduce.merge("regression_spec" => "a b"), /\Aregression_spec must be a file path, not a command or filter: a b\z/],
      [reproduce.merge("regression_spec" => "generated"), /\Aregression_spec must be a file path, not a directory: generated\z/]
    ])
  end

  def test_probe_cannot_touch_the_worktree
    data = bug_script
    data["reproduce"][0]["source"] = 'File.write("scratch.txt", "x"); ' + data["reproduce"][0]["source"]
    run = start_bug
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    refute File.exist?(File.join(run.directory, "worktree", "scratch.txt"))
  end

  def test_refused_repro_report_is_asked_again_on_resume
    data = bug_script
    assert_resume_asks_again("reproduce", data, data["reproduce"][0].merge("clause_ids" => ["outcome:unknown"]), /unknown outcome clause/)
  end

  def test_a_reproduced_defect_is_reported_and_the_probe_that_showed_it_is_kept_where_a_resume_finds_it
    data = bug_script
    reproduced = data["reproduce"][0]
    bad = reproduced.merge("source" => "# a probe that does not show it\n#{reproduced['source']}", "expected_exit" => 7)
    data["reproduce"] = [bad, copy(bad), reproduced]
    data["build"] = [Giraffe::Error.new("stopped at BUILD")]
    runner = Giraffe::Runners::Scripted.new(data)
    run = start_bug
    probe = File.join(run.directory, "probe/probe.rb")
    assert_match(/could not reproduce/, assert_raises(Giraffe::InvalidOutput) { execute(run, runner) }.message)
    assert_equal bad["source"], File.read(probe)
    assert_equal "stopped at BUILD", assert_raises(Giraffe::Error) { execute(run, runner) }.message
    assert_equal reproduced["source"], File.read(probe), "the probe written again replaces the one before"
    assert_equal [0o700, 0o600], [File.dirname(probe), probe].map { |path| File.stat(path).mode & 0o777 }
    assert_equal reproduced, run.state.dig("runtime", "reproduction")
    assert_equal reproduced.slice("steps", "expected", "observed", "code_path", "clause_ids").merge(
      "status" => "reproduced", "base_sha" => run.state.dig("runtime", "base_sha"), "rerun" => "test/greeting_test.rb",
      "evidence" => [{"command" => "ruby stored-probe.rb", "excerpt" => "wrong greeting\n"}]), kept_artifact(run, "repro_report")
    assert_equal [{"ticket" => ticket, "investigation" => kept_artifact(run, "investigation_report"), "outcomes" => clauses,
                   "base_sha" => run.state.dig("runtime", "base_sha")}] * 3, inputs_of_calls_to("reproduce")
  end

  # Stops the process the way a kill would, as the node's attempt is about to end.
  def crash_as_attempt_finishes(run, node)
    run.coordinator.define_singleton_method(:complete) { |name, *rest, **options| name == node ? raise(Crash) : super(name, *rest, **options) }
  end

  # The same, as an artifact of the family is about to be put.
  def crash_as_artifact_is_put(run, family)
    run.coordinator.define_singleton_method(:put_artifact) { |metadata, **options| metadata["family"] == family ? raise(Crash) : super(metadata, **options) }
  end

  def test_a_reproduction_reported_before_a_crash_is_finished_without_running_its_probe_again
    data = bug_script
    runs = File.join(@tmp, "probe-runs")
    data["reproduce"][0]["source"] = %(File.write(#{runs.inspect}, "x", mode: "a"); #{data['reproduce'][0]['source']})
    runner = Giraffe::Runners::Scripted.new(data)
    run = start_bug
    crash_as_attempt_finishes(run, "REPRODUCE")
    assert_raises(Crash) { execute(run, runner) }
    resumed = Giraffe::Run.load(run.path)
    execute(resumed, runner)
    assert_equal "draft_pr", resumed.state["status"]
    assert_equal "x", File.read(runs), "the probe ran once, before the crash"
  end

  def test_a_crash_as_the_reproduction_is_reported_leaves_it_kept_for_the_steps_after
    data = bug_script
    runner = Giraffe::Runners::Scripted.new(data)
    run = start_bug
    crash_as_artifact_is_put(run, "repro_report")
    assert_raises(Crash) { execute(run, runner) }
    assert_equal data["reproduce"][0], run.state.dig("runtime", "reproduction")
    resumed = Giraffe::Run.load(run.path)
    execute(resumed, runner)
    assert_equal "draft_pr", resumed.state["status"]
    assert_equal 1, runner.calls.count { |call| call[:step] == "reproduce" }
  end

  def test_plan_the_repro_contract_refuses_is_not_saved_and_is_asked_again_on_resume
    data = bug_script
    refused = copy(data["plan"][0])
    refused["implementation_plan"]["steps"][0]["evidence"].reject! { |item| item["kind"] == "reproduction" }
    run = assert_resume_asks_again("plan", data, refused, /must cite the repro_report/)
    plans = run.coordinator.snapshot["artifacts"].select { |row| row["family"] == "implementation_plan" }
    assert_equal 1, plans.length, "only the accepted plan is saved"
    assert_equal "current", plans.first["status"]
  end

  def test_plan_the_outcome_contract_refuses_is_asked_again_on_resume
    data = script
    refused = copy(data["plan"][0])
    refused["test_plan"]["coverage"].pop
    assert_resume_asks_again("plan", data, refused, /constraint:input/)
  end

  def test_audit_that_skips_a_clause_is_asked_again_on_resume
    data = script
    refused = copy(data["audit"][0])
    refused["clauses"].pop
    assert_resume_asks_again("audit", data, refused, /no verdict for clause/)
  end

  def test_spec_audit_that_skips_a_changed_spec_is_asked_again_on_resume
    data = bug_script
    data["build"][0]["writes"]["test/other_test.rb"] = data["build"][0]["writes"]["test/greeting_test.rb"]
    refused = copy(data["spec_audit"][0])
    data["spec_audit"][0]["specs"] << refused["specs"][0].merge("ref" => "test/other_test.rb:1")
    assert_resume_asks_again("spec_audit", data, refused, /no entry for changed spec/)
  end

  SHA_A, SHA_B = "a" * 40, "b" * 40

  def spec_proposal(ref, patch = MUTATION) = {"ref" => ref, "behavior" => "does it", "classes" => [], "patch" => patch}

  def proposal_error(specs, paths = %w[spec/a_spec.rb spec/b_spec.rb])
    assert_raises(PrGraph::SpecAuditContract::SpecAuditError) do
      PrGraph::SpecAuditContract.new.validate_proposal!(specs, candidate_sha: SHA_A, base_sha: SHA_B, spec_paths: paths)
    end
  end

  def test_spec_audit_that_fails_coverage_runs_no_mutation_proof
    calls = []
    recorder = Class.new do
      define_method(:initialize) { |log| @log = log }
      define_method(:method_missing) { |name, *|
        @log << name
        raise("mutation machinery used: #{name}")
      }
      define_method(:respond_to_missing?) { |*| true }
    end
    git = recorder.new(calls)
    git.define_singleton_method(:diff) { |*, **| "candidate diff" }
    context = Struct.new(:base_sha, :spec_audit_contract, :worktree, :git, :checks, :run)
                    .new(SHA_B, PrGraph::SpecAuditContract.new, "/nowhere", git, recorder.new(calls), recorder.new(calls))
    proposal = spec_proposal("spec/a_spec.rb:3")
    context.define_singleton_method(:artifact) { |_family| {} }
    context.define_singleton_method(:ask) { |_role, inputs:, &accept| accept.call("specs" => [proposal]) }
    audit = Giraffe::Steps::Verify::SpecAudit.new(context, candidate: SHA_A, changed_paths: ->(*, **) { %w[spec/a_spec.rb spec/b_spec.rb] })
    error = assert_raises(PrGraph::SpecAuditContract::SpecAuditError) { audit.call }
    assert_match(/no entry for changed spec file\(s\): spec\/b_spec\.rb/, error.message)
    assert_empty calls, "no mutation proof may touch the checkout or run a command"
  end

  def test_proposal_check_refuses_a_foreign_ref_before_any_proof
    error = proposal_error([spec_proposal("spec/a_spec.rb:1"), spec_proposal("spec/b_spec.rb:1"), spec_proposal("app.rb:1")])
    assert_match(/did not add or change: app\.rb/, error.message)
  end

  def test_proposal_check_refuses_a_missing_changed_spec_before_any_proof
    assert_match(/no entry for changed spec file\(s\): spec\/b_spec\.rb/, proposal_error([spec_proposal("spec/a_spec.rb:1")]).message)
  end

  def test_proposal_check_refuses_a_duplicate_ref_before_any_proof
    error = proposal_error([spec_proposal("spec/a_spec.rb:1"), spec_proposal("spec/a_spec.rb:1"), spec_proposal("spec/b_spec.rb:1")])
    assert_match(/spec\/a_spec\.rb:1 more than once/, error.message)
  end

  def test_proposal_check_refuses_a_blank_patch_before_any_proof
    error = proposal_error([spec_proposal("spec/a_spec.rb:1", "  \n"), spec_proposal("spec/b_spec.rb:1")])
    assert_match(/patch must be non-empty text/, error.message)
  end

  def test_proposal_check_accepts_a_covering_proposal_without_any_mutation_result
    specs = [spec_proposal("spec/a_spec.rb:1"), spec_proposal("spec/b_spec.rb:2")]
    refs = PrGraph::SpecAuditContract.new.validate_proposal!(specs, candidate_sha: SHA_A, base_sha: SHA_B, spec_paths: %w[spec/a_spec.rb spec/b_spec.rb])
    assert_equal %w[spec/a_spec.rb:1 spec/b_spec.rb:2], refs
  end

  def test_mutation_patch_that_does_not_apply_is_asked_again_on_resume
    assert_mutation_refused(MUTATION.sub("Hello", "Howdy"), /does not apply/)
  end

  def test_corrupt_mutation_identifies_the_failed_example_on_resume
    data = bug_script
    data["build"][0]["writes"]["test/greeting_test.rb"] += "abort unless greeting('Lin') == 'Hello Lin'\n"
    audit = data["spec_audit"].first
    audit["specs"] << audit["specs"].first.merge("ref" => "test/greeting_test.rb:2", "behavior" => "Also greets Lin")
    bad = copy(audit)
    bad["specs"].last["patch"] = MUTATION.sub("@@ -1 +1 @@", "@@ -1,3 +1,3 @@")
    reason = %r{test/greeting_test\.rb:2.*does not apply.*hunk}i
    assert_resume_asks_again("spec_audit", data, bad, reason)
  end

  def test_mutation_that_changes_nothing_is_asked_again_on_resume
    assert_mutation_refused(MUTATION.sub("hello", "Hello"), /changed nothing/)
  end

  def test_mutation_cannot_add_a_gitignored_source_file
    File.write(File.join(@repo, ".gitignore"), "generated/\n")
    assert_mutation_refused(MUTATION + new_file_patch("generated/boom.rb"))
  end

  def test_mutation_cannot_change_an_existing_spec
    line = 'require_relative "../app"; abort "wrong greeting" unless greeting("Ada") == "Hello Ada"'
    assert_mutation_refused("diff --git a/test/greeting_test.rb b/test/greeting_test.rb\n--- a/test/greeting_test.rb\n+++ b/test/greeting_test.rb\n@@ -1 +1 @@\n-#{line}\n+abort 'boom'\n")
  end

  def test_mutation_cannot_rename_a_spec_onto_production_source
    source = 'def greeting(name); "Hello " + name; end'
    assert_mutation_refused("diff --git a/app.rb b/app.rb\ndeleted file mode 100644\n--- a/app.rb\n+++ /dev/null\n@@ -1 +0,0 @@\n-#{source}\n" \
                            "diff --git a/test/greeting_test.rb b/app.rb\nsimilarity index 100%\nrename from test/greeting_test.rb\nrename to app.rb\n")
  end

  def test_only_production_source_can_be_mutated
    %w[app.rb lib/a/b.rb src/x.ts pkg/main.go src/Main.java lib/latest.py app/models/lab_test.rb src/ABTest.java src/app.config.ts
       app/views/a.erb src/App.vue src/Contest.java lib/tasks/a.rake app/views/a.html.haml app/views/a.slim src/a.mjs src/a.cts src/A.svelte
       src/A.kt src/A.swift src/a.php lib/a.heex app/views/api/w.json.jbuilder app/views/a.rabl app/views/a.xml.builder src/app/a.component.html
       views/a.ejs views/a.hbs views/a.liquid scripts/deploy.sh scripts/foo_spec.rb lib/foo_spec.rb scripts/run_minitest_spec.rb].each do |path|
      assert PrGraph::SpecAuditContract.production_source?(path), "#{path} is production source"
    end
    %w[.hidden.rb lib/.hidden.rb notes.txt Gemfile spec/a_spec.rb test/a_test.rb src/a.spec.ts test/support/boom.rb tests/conftest.py
       conftest.py spec_helper.rb test_helper.rb __tests__/x.js config/environments/test.rb jest.config.js pkg/x_test.go lib/x_test.py
       test_x.py src/FooTest.java web/jest.config.js packages/a/vitest.config.ts jest.config.ts vite.config.ts src/foo_test.ts
       Tests/AppTests/FooTests.swift Tests/AppTests/Helpers.swift src/x.test.mjs src/FooTests.java config/locales/en.yml bin/tool app/assets/a.scss].each do |path|
      refute PrGraph::SpecAuditContract.production_source?(path), "#{path} is not production source"
    end
  end

  def mutation_runner(checks, **options)
    target = Giraffe::MutationRunner::Target.new(worktree: repo, candidate: git.head(repo))
    Giraffe::MutationRunner.new(git: git, checks: checks, target: target, **options)
  end

  def app_patch(line) = "diff --git a/app.rb b/app.rb\n--- a/app.rb\n+++ b/app.rb\n@@ -1 +1 @@\n-puts 'base'\n+#{line}\n"

  def test_mutation_runner_runs_a_command_unmutated_once_and_each_mutation_in_its_own_checkout
    checks = ScriptedChecks.new(0, 1, 1, 0, 1)
    runner = mutation_runner(checks)
    assert_equal 1, runner.prove(app_patch("puts 'one'"), command: ["spec-a"])["exit_code"]
    assert_equal 1, runner.prove(app_patch("puts 'two'"), command: ["spec-a"])["exit_code"]
    assert_equal 1, runner.prove(app_patch("puts 'three'"), command: ["spec-b"])["exit_code"]
    trees, sources, commands = checks.runs.transpose
    assert_equal [["spec-a"], ["spec-a"], ["spec-a"], ["spec-b"], ["spec-b"]], commands
    assert_equal ["puts 'base'\n", "puts 'one'\n", "puts 'two'\n", "puts 'base'\n", "puts 'three'\n"], sources
    assert_equal trees.uniq, trees, "a mutation never runs where an earlier run left anything behind"
  end

  def test_mutation_runner_blames_the_candidate_when_a_spec_fails_unmutated
    checks = ScriptedChecks.new(1)
    error = assert_raises(Giraffe::BaselineFailed) { mutation_runner(checks).prove(app_patch("puts 'one'"), command: ["spec-a"]) }
    assert_match(/spec-a fails from a clean checkout.*ran/, error.message)
    assert_equal 1, checks.runs.length, "a failing baseline never runs the mutation"
  end

  def test_mutation_runner_treats_skips_as_untested_on_either_side
    checks = Giraffe::Checks.new(config, command: @command)
    runner = mutation_runner(checks)
    [true, false].each do |skip_baseline|
      code = "skip = File.read('app.rb').include?('base') == #{skip_baseline}; " \
             'puts "1 runs, 0 assertions, 0 failures, 0 errors, #{skip ? 1 : 0} skips"'
      proof = runner.prove(app_patch("puts 'one'"), command: [RbConfig.ruby, "-e", code])
      assert_equal "skipped", proof.fetch("result")
      assert_equal skip_baseline, proof.fetch("baseline_skipped", false)
    end
  end

  def test_mutation_runner_asks_the_injected_policy_what_counts_as_production
    checks = ScriptedChecks.new(0)
    runner = mutation_runner(checks, production: ->(_path) { false })
    error = assert_raises(Giraffe::InvalidOutput) { runner.prove(app_patch("puts 'one'"), command: ["spec-a"]) }
    assert_match(/existing production source only: app\.rb/, error.message)
    assert_equal ["puts 'base'\n"], checks.runs.map { |_tree, source, _command| source }, "a refused patch never runs"
  end

  def test_mutation_runner_refuses_a_new_file_before_running_anything
    checks = ScriptedChecks.new
    error = assert_raises(Giraffe::InvalidOutput) { mutation_runner(checks).prove(new_file_patch("lib/new.rb"), command: ["spec-a"]) }
    assert_match(/existing production source only: lib\/new\.rb/, error.message)
    assert_empty checks.runs
  end

  def test_mutation_runner_accepts_tracked_extensionless_executables_in_bin_and_exe
    assert PrGraph::SpecAuditContract.production_source?("bin/giraffe", root: ROOT)

    {
      "bin/giraffe" => "#!/usr/bin/env ruby\nputs 'base'\n",
      "exe/helper" => "#!/bin/sh\necho base\n",
      "bin/data" => "plain text\n",
      "tests/x_test.rb" => "# test\n",
      ".github/workflows/test.yml" => "name: ci\n"
    }.each do |rel, body|
      full = File.join(@repo, rel)
      FileUtils.mkdir_p(File.dirname(full))
      File.write(full, body)
    end
    @git.commit(@repo, message: "add executables and non-production files")
    File.write(File.join(@repo, "bin/scratch"), "#!/usr/bin/env ruby\nputs 'x'\n")

    checks = ScriptedChecks.new(0, 1, 1)
    runner = mutation_runner(checks)
    bin_patch = "diff --git a/bin/giraffe b/bin/giraffe\n--- a/bin/giraffe\n+++ b/bin/giraffe\n@@ -1,2 +1,2 @@\n #!/usr/bin/env ruby\n-puts 'base'\n+puts 'mutated'\n"
    exe_patch = "diff --git a/exe/helper b/exe/helper\n--- a/exe/helper\n+++ b/exe/helper\n@@ -1,2 +1,2 @@\n #!/bin/sh\n-echo base\n+echo mutated\n"
    assert_equal 1, runner.prove(bin_patch, command: ["spec-a"])["exit_code"]
    assert_equal 1, runner.prove(exe_patch, command: ["spec-a"])["exit_code"]

    refused_patches = [
      ["tests/x_test.rb", "diff --git a/tests/x_test.rb b/tests/x_test.rb\n--- a/tests/x_test.rb\n+++ b/tests/x_test.rb\n@@ -1 +1 @@\n-# test\n+# mutated test\n"],
      [".github/workflows/test.yml", "diff --git a/.github/workflows/test.yml b/.github/workflows/test.yml\n--- a/.github/workflows/test.yml\n+++ b/.github/workflows/test.yml\n@@ -1 +1 @@\n-name: ci\n+name: mutated\n"],
      ["bin/data", "diff --git a/bin/data b/bin/data\n--- a/bin/data\n+++ b/bin/data\n@@ -1 +1 @@\n-plain text\n+changed text\n"],
      ["bin/data", "diff --git a/bin/data b/bin/data\n--- a/bin/data\n+++ b/bin/data\n@@ -1 +1,2 @@\n+#!/usr/bin/env ruby\n plain text\n"],
      ["bin/scratch", "diff --git a/bin/scratch b/bin/scratch\n--- a/bin/scratch\n+++ b/bin/scratch\n@@ -1,2 +1,2 @@\n #!/usr/bin/env ruby\n-puts 'x'\n+puts 'y'\n"]
    ]
    refused_patches.each do |path, patch|
      error = assert_raises(Giraffe::InvalidOutput) { runner.prove(patch, command: ["spec-a"]) }
      assert_match(/existing production source only: #{Regexp.escape(path)}/, error.message)
    end
  end

  def test_ignored_files_a_checkout_hook_provides_stay_available_to_specs
    File.write(File.join(@repo, ".gitignore"), "generated/\n")
    hook = File.join(@repo, ".git/hooks/post-checkout")
    File.write(hook, "#!/bin/sh\nmkdir -p generated && echo > generated/helper.rb\n")
    File.chmod(0o755, hook)
    data = bug_script
    data["build"][0]["writes"]["test/greeting_test.rb"] = %(require_relative "../generated/helper"; #{data['build'][0]['writes']['test/greeting_test.rb']})
    run = start_bug
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 1, run.coordinator.snapshot["attempts"].values.count { |attempt| attempt["node"] == "BUILD" }
  end

  def test_mutation_that_hangs_counts_as_caught
    data = bug_script
    data["spec_audit"][0]["specs"][0]["patch"] = MUTATION.sub('"hello " + name', "sleep 30")
    run = start_bug(check_timeout: 2)
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 124, verification_of(run).dig("mutation_proofs", 0, "exit_code")
  end

  def test_check_past_its_limits_is_a_failed_check
    checks = Giraffe::Checks.new(config(check_timeout: 1), command: @command)
    slow, noisy = checks.run(@tmp, commands: [[RbConfig.ruby, "-e", "sleep 30"], [RbConfig.ruby, "-e", 'print "x" * 3_000_000']])
    assert_equal [124, 124], [slow["exit_code"], noisy["exit_code"]]
    assert_match(/timed out/, slow["excerpt"])
    assert_match(/exceeds/, noisy["excerpt"])
  end

  def test_check_output_never_carries_a_token
    checks = Giraffe::Checks.new(config, command: @command)
    result = checks.run(@tmp, commands: [[RbConfig.ruby, "-e", %(puts "before ghp_" + "a" * 36 + " after")]]).first
    assert_equal "before [REDACTED] after\n", result["excerpt"]
  end

  def test_cutting_check_output_cannot_leave_part_of_a_token
    checks = Giraffe::Checks.new(config, command: @command)
    result = checks.run(@tmp, commands: [[RbConfig.ruby, "-e", %(print "ghp_" + "a" * 36 + "." * 11_990)]]).first
    assert_equal "[REDACTED]#{'.' * 11_990}", result["excerpt"]
    result = checks.run(@tmp, commands: [[RbConfig.ruby, "-e", %(print "." * 20_000 + "end")]]).first
    assert_equal "#{'.' * 11_997}end", result["excerpt"]
  end

  def test_one_of_reports_what_each_shape_lacks_and_refuses_an_output_fitting_both
    refusal = ->(schema, value) { assert_raises(Giraffe::InvalidOutput) { Giraffe::Schema.validate!(value, schema: schema) }.message }
    either = {"oneOf" => [{"type" => "object", "required" => ["a"]}, {"type" => "object", "required" => ["b"]}]}
    assert_equal({"a" => 1}, Giraffe::Schema.validate!({"a" => 1}, schema: either))
    assert_equal "output must match exactly one of: object at root is missing required properties: a OR object at root is missing required properties: b", refusal[either, {}]
    assert_match(/does not match exactly one/, refusal[either, {"a" => 1, "b" => 1}])
    long = {"oneOf" => [{"type" => "array", "items" => {"type" => "string"}}, {"type" => "object"}]}
    assert_equal 8, refusal[long, Array.new(20, 1)].scan("is not a string").length, "a refusal stays short enough to store"
  end

  def test_a_schema_json_schemer_calls_invalid_is_refused
    assert_equal({"type" => "object"}, Giraffe::Schema.check!({"type" => "object"}))
    error = assert_raises(Giraffe::InvalidOutput) { Giraffe::Schema.check!({"type" => "bogus"}) }
    assert_match(%r{\Ainvalid schema: .*`/type`}, error.message)
  end

  def test_runner_reporting_an_impossible_cost_keeps_its_reservation
    data = script
    data["triage"] = [{"output" => triage, "cost_usd" => -1.0}]
    run = start
    assert_match(/invalid cost/, assert_raises(Giraffe::InvalidOutput) { execute(run, data) }.message)
    assert_equal run.config["call_budget_usd"], spent(run)
  end

  def test_failed_call_bills_what_it_reported
    failure = Giraffe::Error.new("runner failed")
    failure.usage = {"cost_usd" => 0.5, "turns" => 1}
    data = script
    data["triage"] = [failure]
    run = start
    assert_raises(Giraffe::Error) { execute(run, data) }
    assert_equal [0.5, "failed"], Giraffe::CallLedger.new(run).entries.values.first.values_at("charge", "state")
  end

  def test_run_budget_limits_later_calls_and_stops_once_spent
    thin = {"questions" => [], "summary" => "thin"}
    data = script
    data["triage"] = [{"output" => thin, "cost_usd" => 0.25}, {"output" => thin, "cost_usd" => 0.05}, triage]
    runner = Giraffe::Runners::Scripted.new(data)
    run = start(run_budget_usd: 0.3005)
    assert_raises(Giraffe::InvalidOutput) { execute(run, runner) }
    assert_in_delta 0.0505, runner.calls.last[:budget_usd], 0.0001
    assert_match(/budget exhausted/, assert_raises(Giraffe::Error) { execute(run, runner) }.message)
    assert_equal 2, runner.calls.length
  end

  def test_whitespace_only_regression_output_still_records_the_run
    data = bug_script
    data["build"][0]["writes"]["test/greeting_test.rb"] = %(require_relative "../app"; (puts "  "; exit 1) unless greeting("Ada") == "Hello Ada"\n)
    run = start_bug
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    assert_equal "exit 1", verification_of(run).dig("regression", "base", "excerpt")
  end

  def test_regression_candidate_side_runs_from_a_clean_checkout
    File.write(File.join(@repo, ".gitignore"), "generated/\n")
    data = bug_script
    spec = data["build"][0]["writes"].delete("test/greeting_test.rb")
    data["reproduce"][0]["regression_spec"] = "checks/greeting_check.rb"
    data["build"][0]["writes"]["checks/greeting_check.rb"] = %(require_relative "../generated/helper"; #{spec})
    data["build"] << {"output" => {"questions" => [], "summary" => "Made the check self-contained"}, "writes" => {"checks/greeting_check.rb" => spec}}
    data["review"] << data["review"][0]
    data["audit"] << data["audit"][0]
    data.delete("spec_audit")
    prepare = "require 'fileutils'; FileUtils.mkdir_p('generated'); File.write('generated/helper.rb', ''); load 'checks/greeting_check.rb'"
    run = start(checks: [[RbConfig.ruby, "-e", prepare]], spec_command: [RbConfig.ruby, "{spec}"])
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 2, run.coordinator.snapshot["attempts"].values.count { |attempt| attempt["node"] == "BUILD" }
  end

  def test_spec_needing_ignored_state_goes_red_instead_of_faking_a_kill
    File.write(File.join(@repo, ".gitignore"), "generated/\n")
    data = bug_script
    spec = data["build"][0]["writes"]["test/greeting_test.rb"]
    data["build"][0]["writes"]["test/greeting_test.rb"] = %(require_relative "../generated/helper"; #{spec})
    data["build"] << {"output" => {"questions" => [], "summary" => "Made the spec self-contained"}, "writes" => {"test/greeting_test.rb" => spec}}
    data["review"] << data["review"][0]
    data["audit"] << data["audit"][0]
    data["spec_audit"] << data["spec_audit"][0]
    prepare = "require 'fileutils'; FileUtils.mkdir_p('generated'); File.write('generated/helper.rb', ''); load 'test/greeting_test.rb'"
    run = start(checks: [[RbConfig.ruby, "-e", prepare]], spec_command: [RbConfig.ruby, "{spec}"])
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 2, run.coordinator.snapshot["attempts"].values.count { |attempt| attempt["node"] == "BUILD" }
    assert_includes @runner.calls.select { |call| call[:step] == "build" }.last[:prompt], "clean checkout"
  end

  def unverifiable_audit(data)
    copy(data["audit"][0]).tap do |audit|
      audit["clauses"][0] = {"clause_id" => clauses[0], "verdict" => "unverifiable", "reason" => "Cannot tell from here"}
    end
  end

  def unmet_audit(data)
    unverifiable_audit(data).tap { |audit| audit["clauses"][0]["verdict"] = "unmet" }
  end

  def test_unverifiable_audit_asks_a_person_and_resumes_verify_directly
    data = script
    data["audit"] = [unverifiable_audit(data), data["audit"][0]]
    runner = Giraffe::Runners::Scripted.new(data)
    run = start
    execute(run, runner)
    assert_equal "waiting_for_answers", run.state["status"]
    question = run.state["questions"].first
    assert_includes question["text"], "Cannot tell from here"
    assert_includes question["text"], @git.head(build_worktree(run))
    assert_equal 1, runner.calls.count { |call| call[:step] == "audit" }
    run.answer(question["id"], text: "The browser suite passed on this candidate")
    execute(run, runner)
    assert_equal "draft_pr", run.state["status"]
    assert_includes runner.calls.select { |call| call[:step] == "audit" }.last[:prompt], "browser suite passed"
    assert_equal 1, calls_to("build").size
    assert_equal 1, calls_to("review").size
    assert_equal 1, run.coordinator.snapshot["attempts"].values.count { |row| row["node"] == "VERIFY" }
  end

  def test_red_build_asked_about_itself_is_not_asked_again_once_answered
    data = script
    data["audit"] = [unmet_audit(data), data["audit"][0]]
    data["review"] *= 2
    data["build"] += [{"output" => {"questions" => ["Can someone run the browser suite?"]}}, {"output" => {"questions" => [], "summary" => "Nothing to change"}}]
    runner = Giraffe::Runners::Scripted.new(data)
    run = start
    execute(run, runner)
    question = run.state["questions"].first
    assert_equal "Can someone run the browser suite?", question["text"]
    run.answer(question["id"], text: "It passed on this candidate")
    execute(run, runner)
    assert_equal "draft_pr", run.state["status"]
  end

  def distinct_edits_script(count, audit_rows: nil)
    data = script
    data["build"] += (1..count).map { |n| edit("Attempt #{n}", "puts 'fixed v#{n}'\n") }
    data["review"] *= (count + 1)
    data["audit"] = audit_rows || ([unmet_audit(data)] * (count + 1))
    data
  end

  def test_same_verify_cause_without_human_answer_reaches_recurrence_stop
    data = distinct_edits_script(4)
    runner = Giraffe::Runners::Scripted.new(data)
    run = start
    error = assert_raises(PrGraph::Coordinator::CoordinatorError) { execute(run, runner) }
    assert_match(/recurring failure.*verification:ac_audit:.*found unmet criteria/, error.message)
    assert_equal "paused", run.state["status"]
    snapshot = run.coordinator.snapshot
    assert snapshot.dig("failure_queue", "stopped")
    stop_id = snapshot.dig("failure_queue", "active_stops").first.fetch("stop_id")
    question = run.state["questions"].first
    assert_equal stop_id, question["id"]
    assert_equal "recurrence_stop", question["kind"]
    assert_empty @github.calls
  end

  def test_distinct_verify_causes_do_not_add_up_to_a_recurrence_stop
    data = copy(bug_script)
    bad = copy(data["spec_audit"][0]).tap { |row| row["specs"][0]["classes"] = ["restates_literal"] }
    other_class = copy(data["spec_audit"][0]).tap { |row| row["specs"][0]["classes"] = ["mocks_subject"] }
    unmet_other_clause = copy(data["audit"][0]).tap { |row| row["clauses"][1] = {"clause_id" => clauses[1], "verdict" => "unmet", "reason" => "Input is absent"} }
    data["build"] += (1..4).map do |n|
      {"output" => {"questions" => [], "summary" => "Fix #{n}"}, "writes" => {"test/greeting_test.rb" => %(# try #{n}\n) + data["build"][0]["writes"]["test/greeting_test.rb"]}}
    end
    data["review"] *= 5
    data["audit"] = [data["audit"][0], data["audit"][0], unmet_audit(data), unmet_other_clause, data["audit"][0]]
    data["spec_audit"] = [bad, other_class] + ([data["spec_audit"][0]] * 3)
    run = start_bug
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    queue = run.coordinator.snapshot.fetch("failure_queue")
    refute queue["stopped"]
    assert_empty queue["stops"]
    assert_equal 4, queue["findings"].map { |finding| finding["failure_id"] }.uniq.length
  end

  def test_verify_failure_identity_stabilizes_noise_and_distinguishes_causes
    klass = Giraffe::Steps::Verify::FailureIdentity
    base = klass.for("reason" => "spec /tmp/giraffe-proof-111/tree/spec.rb fails from a clean checkout with no mutation applied (exit 1): 0x1a sha #{'a' * 40} #{'11111111-1111-4111-8111-111111111111'} 0.25s --seed 12")
    same = klass.for("reason" => "spec /tmp/giraffe-proof-222/tree/spec.rb fails from a clean checkout with no mutation applied (exit 1): 0x2b sha #{'b' * 40} #{'22222222-2222-4222-8222-222222222222'} 1.40s --seed 99")
    assert_equal base, same
    assert_match PrGraph::FailureLog::ID, base
    check_a = klass.for("reason" => "Executable verification failed", "checks" => [{"command" => ["test"], "exit_code" => 1, "excerpt" => "Failure in test_alpha"}])
    check_b = klass.for("reason" => "Executable verification failed", "checks" => [{"command" => ["test"], "exit_code" => 1, "excerpt" => "Failure in test_beta"}])
    refute_equal check_a, check_b
    spec_pass = klass.for("reason" => "spec_audit flagged", "spec_audit" => {"specs" => [{"ref" => "a_test.rb:4", "classes" => [], "mutation" => {"result" => "pass"}}]})
    spec_same = klass.for("reason" => "spec_audit flagged", "spec_audit" => {"specs" => [{"ref" => "a_test.rb:4", "classes" => ["passes_without_change"], "mutation" => {"result" => "pass"}}]})
    spec_diff = klass.for("reason" => "spec_audit flagged", "spec_audit" => {"specs" => [{"ref" => "a_test.rb:9", "classes" => ["mocks_subject"], "mutation" => {"result" => "fail"}}]})
    assert_equal spec_pass, spec_same
    refute_equal spec_pass, spec_diff
    screen_a = klass.for("reason" => "Screens look broken: hud.png: cut off", "screens" => [{"name" => "hud.png", "verdict" => "broken", "note" => "text cut"}])
    screen_b = klass.for("reason" => "Screens look broken: menu.png: cut off", "screens" => [{"name" => "menu.png", "verdict" => "broken", "note" => "text cut"}])
    refute_equal screen_a, screen_b
  end

  def test_human_answer_resets_recurrence_count
    data = script
    data["audit"] = ([unmet_audit(data)] * 4) + [data["audit"][0]]
    data["review"] *= 5
    data["build"] += Array.new(4) { {"output" => {"questions" => [], "summary" => "Nothing to change"}} }
    runner = Giraffe::Runners::Scripted.new(data)
    run = start
    4.times do
      execute(run, runner)
      assert_equal "waiting_for_answers", run.state["status"]
      run.answer(run.state["questions"].first["id"], text: "Please keep verifying")
    end
    execute(run, runner)
    assert_equal "draft_pr", run.state["status"]
    snapshot = run.coordinator.snapshot
    refute snapshot.dig("failure_queue", "stopped")
    coverage = snapshot.fetch("outcome_coverage")
    builds = coverage.fetch("history").select { |row| row["node"] == "BUILD" }
    statuses = builds.map { |row| row.fetch("clauses").map { |clause| clause.fetch("status") }.uniq }
    assert_equal [["advanced"]] + [["unchanged"]] * 4, statuses
    assert_includes coverage.dig("clauses", clauses.first, "supports").map { |row| row.fetch("node") }, "BUILD"

    batch_data = distinct_edits_script(6)
    batch_data["build"][3] = {"output" => {"questions" => ["Need direction on clause 1"]}}
    batch_data["build"].insert(4, edit("Attempt 3 after answer", "puts 'fixed after answer 1'\n"))
    batch_runner = Giraffe::Runners::Scripted.new(batch_data)
    second_run = start
    execute(second_run, batch_runner)
    assert_equal "waiting_for_answers", second_run.state["status"]
    assert_equal 2, second_run.coordinator.snapshot.dig("failure_queue", "processed").length
    second_run.answer(second_run.state["questions"].first["id"], text: "Try adjusting clause 1 wording")
    assert_equal 2, second_run.coordinator.snapshot.dig("failure_queue", "cleared_batch_ids").length
    error = assert_raises(PrGraph::Coordinator::CoordinatorError) { execute(second_run, batch_runner) }
    assert_match(/recurring failure/, error.message)
    assert_equal 5, second_run.coordinator.snapshot.dig("failure_queue", "processed").length
  end

  def test_cli_answer_lifts_recurrence_stop_durably_and_second_stop_tracks_only_active_stop
    require_relative "../lib/giraffe/control"
    db_path = sqlite_path
    cfg = config(store: "mirrored", backend: "sqlite", database: db_path)
    run = Giraffe::Run.start(cfg, ticket: ticket)
    data = distinct_edits_script(8)
    green_audit = copy(script["audit"][0])
    data["audit"] = ([unmet_audit(data)] * 4) + [green_audit]
    runner = Giraffe::Runners::Scripted.new(data)
    assert_raises(PrGraph::Coordinator::CoordinatorError) { execute(run, runner) }

    stop_id = cli("status", run.path).dig("questions", 0, "id")
    commands = Giraffe::Control::RunCommands.new(cfg)
    assert_equal %w[sync cancel answer], commands.available(run.reload!, snapshot: Giraffe::GraphView.new(run).snapshot)

    failures_file = Giraffe::LocalStore.sibling(run.path, ".failures.jsonl")
    before_failures = File.binread(failures_file)
    assert_raises(Giraffe::UnstorableContent) { run.answer(stop_id, text: "ghp_#{'a' * 36}") }
    assert_equal before_failures, File.binread(failures_file)

    cli("answer", run.path, stop_id, "Verify the greeting directly against app.rb")
    run.reload!
    assert_nil run.state["error"]
    assert_empty run.state["questions"]
    assert_equal %w[sync cancel resume], commands.available(run, snapshot: Giraffe::GraphView.new(run).snapshot)
    queue = Giraffe::Run.load(run.path).coordinator.snapshot.fetch("failure_queue")
    refute queue["stopped"]
    assert_empty queue["active_stops"]
    assert_equal [stop_id], queue["resumes"].first.fetch("lifted_stop_ids")
    assert_equal 3, queue["cleared_batch_ids"].length

    restored = cli("restore", run.id, "--database", db_path, "--ticket", ticket["id"], "--destination", File.join(@tmp, "restored-lift"))
    restored_queue = Giraffe::Run.load(restored["path"]).coordinator.snapshot.fetch("failure_queue")
    refute restored_queue["stopped"]
    assert_equal queue["resumes"], restored_queue["resumes"]

    execute(run, runner)
    assert_equal "draft_pr", run.state["status"]
    build_prompts = runner.calls.select { |call| call[:step] == "build" }.map { |call| call[:prompt] }
    assert_includes build_prompts.last, "Verify the greeting directly against app.rb"

    # Answering by raw stop_id also lifts a stop when state["questions"] is empty and allows a later independent stop.
    bare_run = start
    bare_runner = Giraffe::Runners::Scripted.new(distinct_edits_script(8))
    assert_raises(PrGraph::Coordinator::CoordinatorError) { execute(bare_run, bare_runner) }
    first_stop = bare_run.coordinator.snapshot.dig("failure_queue", "active_stops").first.fetch("stop_id")
    bare_run.update(questions: [])
    bare_run.answer(first_stop, text: "Try a different fix")
    refute bare_run.coordinator.snapshot.dig("failure_queue", "stopped")
    second_error = assert_raises(PrGraph::Coordinator::CoordinatorError) { execute(bare_run, bare_runner) }
    assert_match(/recurring failure/, second_error.message)
    after_second = bare_run.coordinator.snapshot.fetch("failure_queue")
    assert_equal 2, after_second["stops"].length
    assert_equal 1, after_second["active_stops"].length
    refute_equal first_stop, after_second["active_stops"].first.fetch("stop_id")
  end

  # A screen check that draws the named pictures, the way a browser suite's --shots does.
  def draws(*names)
    [RbConfig.ruby, "-e", "%w[#{names.join(' ')}].each { |name| File.binwrite(File.join(ARGV[0], name), 'picture of ' + name) }", "{shots}"]
  end

  def ruled(*rows) = copy(script["audit"][0]).merge("screens" => rows)
  def looks_fine(name) = {"name" => name, "verdict" => "fits", "note" => "All of it is on the screen"}
  def looks_broken(name, note) = {"name" => name, "verdict" => "broken", "note" => note}
  def calls_to(role) = @runner.calls.select { |call| call[:step] == role }
  def edit(summary, content) = {"output" => {"questions" => [], "summary" => summary}, "writes" => {"app.rb" => content}}

  # The cut-down HUD of the first version of CHUNKY-22, in real Chrome through the real macOS sandbox. Every gate
  # passed it. A person found it in a screenshot, and its fix, 81d2a72, measures what this fixture does.
  def test_the_line_that_ran_off_a_phone_at_695756d_cannot_reach_a_draft
    skip "no Chrome here to draw with" unless ScreenFit.chrome
    fixture = ->(name) { File.read(File.join(ROOT, "tests/fixtures/screens", name), encoding: "UTF-8") }
    data = script
    data["build"][0]["writes"].merge!("hud.html" => fixture["hud_695756d.html"], "fit_check.rb" => fixture["fit_check.rb"])
    data["build"] << {"output" => {"questions" => [], "summary" => "Two short rows"}, "writes" => {"hud.html" => fixture["hud_81d2a72.html"]}}
    data["review"] *= 2
    data["audit"] = [ruled(looks_fine("hud-320.png"), looks_fine("hud-390.png"))]
    check = [RbConfig.ruby, "fit_check.rb", "hud.html", "{shots}"]
    run = start(screen_checks: [check], sandbox_checks: RbConfig::CONFIG["host_os"].include?("darwin"))
    execute(run, data)
    verifications = run.coordinator.snapshot["artifacts"].select { |row| row["family"] == "verification" }
    stopped = JSON.parse(File.read(File.join(run.directory, verifications.first["content_ref"])))
    assert_equal 1, stopped["failures"]
    assert_equal 1, stopped["checks"].last["exit_code"]
    assert_match(/FAIL at 320 wide: "Hood up .* 100%" ends at \d+/, stopped["checks"].last["excerpt"])
    assert_match(/FAIL at 320 wide/, calls_to("build").last[:prompt], "BUILD hears where the line ended")
    assert_equal 1, calls_to("audit").length, "nothing is paid to audit a screen that does not fit"
    assert_equal "draft_pr", run.state["status"]
    refute_equal stopped["candidate_sha"], run.coordinator.snapshot["published"]["candidate_sha"]
    assert_equal %w[hud-320.png hud-390.png], verification_of(run)["screenshots"].map { |shot| shot["name"] }
    assert_equal "\x89PNG".b, File.binread(verification_of(run)["screenshots"].first["path"], 4), "they are real pictures"
  end

  def test_a_failing_screen_check_goes_red_before_an_audit_is_paid_for
    data = script
    data["build"] << edit("Made it fit", "puts 'fixed again'\n")
    data["review"] *= 2
    fits_once_fixed = [RbConfig.ruby, "-e", "abort 'it ends at 467 of 390' unless File.read('app.rb').include?('again')"]
    run = start(screen_checks: [fits_once_fixed])
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 1, calls_to("audit").length
    assert_includes calls_to("build").last[:prompt], "it ends at 467 of 390"
    assert_equal 1, @github.calls.length
  end

  def test_what_a_screen_check_draws_is_kept_and_the_auditor_must_rule_on_each_picture
    data = script
    data["audit"] = [ruled(looks_fine("a.png"), looks_fine("b.png"))]
    run = assert_resume_asks_again("audit", data, ruled(looks_fine("a.png")), /b\.png/, screen_checks: [draws("a.png", "b.png")], store: "mirrored")
    shots = verification_of(run)["screenshots"]
    assert_equal %w[a.png b.png], shots.map { |shot| shot["name"] }
    assert_equal "picture of b.png", File.read(shots.last["path"])
    assert_equal Digest::SHA256.hexdigest("picture of b.png"), shots.last["sha256"]
    assert_includes calls_to("audit").last[:prompt], shots.last["path"]
    assert_includes calls_to("plan").first[:prompt], "{shots}", "PLAN knows what will look at the screen"
    assert_equal "{shots}", verification_of(run)["checks"].last["command"].last, "recorded as declared, not with a directory that is gone"
    assert_empty @git.call(File.join(run.directory, "worktree"), "status", "--porcelain"), "they drew in a checkout of their own"
    assert_equal [%w[a.png fits], %w[b.png fits]], verification_of(run)["screens"].map { |row| row.values_at("name", "verdict") }
    assert_includes File.read(ENV["FAKE_TEMPER_CONTEXT"]), shots.last["sha256"], "the store knows which picture was ruled on"
    refute_includes File.read(ENV["FAKE_TEMPER_CONTEXT"]), "picture of b.png", "but the picture stays on this host"
  end

  def test_a_link_a_candidate_planted_is_not_kept_as_a_picture
    private_file = File.join(@tmp, "private.png")
    File.write(private_file, "not for anyone")
    plants = [RbConfig.ruby, "-e", "File.symlink(#{private_file.inspect}, File.join(ARGV[0], 'planted.png')); File.write(File.join(ARGV[0], 'real.png'), 'pixels')", "{shots}"]
    data = script
    data["audit"] = [ruled(looks_fine("real.png"))]
    run = start(screen_checks: [plants])
    execute(run, data)
    assert_equal %w[real.png], verification_of(run)["screenshots"].map { |shot| shot["name"] }
  end

  def test_a_screen_ruled_broken_stops_the_draft_and_asks_a_person_to_look_at_that_picture
    data = script
    data["audit"] = [ruled(looks_broken("hood.png", "The line runs off the right edge")), ruled(looks_fine("hood.png"))]
    data["review"] *= 2
    data["build"] << {"output" => {"questions" => [], "summary" => "Nothing to change"}}
    runner = Giraffe::Runners::Scripted.new(data)
    run = start(screen_checks: [draws("hood.png")])
    execute(run, runner)
    assert_equal "waiting_for_answers", run.state["status"]
    assert_empty @github.calls
    picture = verification_of(run)["screenshots"].first["path"]
    assert_includes calls_to("build").last[:prompt], "The line runs off the right edge"
    assert_includes calls_to("build").last[:prompt], picture
    question = run.state["questions"].first
    assert_includes question["text"], "The line runs off the right edge"
    assert_includes question["text"], picture
    run.answer(question["id"], text: "That is a known leftover, fine for this ticket")
    execute(run, runner)
    assert_equal "draft_pr", run.state["status"]
    assert_includes calls_to("audit").last[:prompt], "known leftover"
  end

  def test_a_ui_ticket_whose_screen_checks_drew_nothing_goes_red
    data = script
    data["plan"][0]["ui"] = true
    data["build"] << edit("Took a screenshot of it", "puts 'fixed again'\n")
    data["review"] *= 2
    data["audit"] = [ruled(looks_fine("a.png"))]
    draws_once_fixed = [RbConfig.ruby, "-e", "File.write(File.join(ARGV[0], 'a.png'), 'pixels') if File.read('app.rb').include?('again')", "{shots}"]
    run = start(screen_checks: [draws_once_fixed])
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 2, run.coordinator.snapshot["attempts"].values.count { |attempt| attempt["node"] == "BUILD" }
    assert_match(/no screenshot/, calls_to("build").last[:prompt])
    assert_equal 1, calls_to("audit").length
  end

  # Triage's flag alone: PLAN saying otherwise does not make the screen visible to anything.
  def test_a_ui_ticket_nothing_can_see_asks_a_person_to_look_at_each_candidate
    data = script
    data["triage"][0]["ui"] = true
    broken = copy(data["audit"][0])
    broken["clauses"][0] = {"clause_id" => clauses[0], "verdict" => "unmet", "reason" => "A person saw it run off the screen"}
    data["audit"] = [broken, data["audit"][0]]
    data["build"] << edit("Made it fit", "puts 'fixed again'\n")
    data["review"] *= 2
    runner = Giraffe::Runners::Scripted.new(data)
    run = start
    execute(run, runner)
    assert_equal "waiting_for_answers", run.state["status"]
    assert_empty calls_to("audit"), "a person looks before an audit is paid for"
    first = run.state["questions"].first
    worktree = File.join(run.directory, "worktree")
    assert_includes first["text"], @git.head(worktree)
    run.answer(first["id"], text: "It runs off the right edge at 390 wide")
    execute(run, runner)
    assert_includes calls_to("audit").first[:prompt], "runs off the right edge"
    assert_equal "waiting_for_answers", run.state["status"]
    second = run.state["questions"].first
    assert_includes second["text"], @git.head(worktree), "what was seen on one candidate says nothing about the next"
    refute_equal first["id"], second["id"]
    run.answer(second["id"], text: "All of it is on the screen now")
    execute(run, runner)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 1, @github.calls.length
  end

  # With the network open, what a screen check can read can leave.
  def test_a_screen_check_gets_the_network_and_little_of_the_home_directory
    skip "the sandbox is macOS only" unless RbConfig::CONFIG["host_os"].include?("darwin")
    home = File.join(File.realpath(@tmp), "home")
    FileUtils.mkdir_p(%w[.ssh tool/bin tool/lib].map { |path| File.join(home, path) })
    {".ssh/id" => "private", "notes.txt" => "private", "tool/lib/runtime" => "a tool's own file", "tool/credentials.toml" => "private", ".gitconfig" => "[user]\n"}.each { |path, text| File.write(File.join(home, path), text) }
    ENV["HOME"] = home
    ENV["PATH"] = "#{File.join(home, 'tool/bin')}:#{ENV['PATH']}"
    server = TCPServer.new("127.0.0.1", 0)
    connects = [RbConfig.ruby, "-rsocket", "-e", "TCPSocket.new('127.0.0.1', #{server.addr[1]})"]
    reads = ->(path) { [RbConfig.ruby, "-e", "File.read(#{File.join(home, path).inspect})"] }
    outside = File.join(Etc.getpwuid.dir, ".giraffe-sandbox-probe-#{Process.pid}")
    writes_outside = [RbConfig.ruby, "-e", "File.write(#{outside.inspect}, 'x')"]
    checks = Giraffe::Checks.new(config(sandbox_checks: true), command: @command)
    plain = ->(command) { checks.run(@repo, commands: [command]).first["exit_code"] }
    open = ->(command) { checks.run(@repo, commands: [command], network: true).first["exit_code"] }

    refute_equal 0, plain[connects], "an ordinary check stays off the network"
    assert_equal 0, plain[reads["notes.txt"]], "and reads as it always has"
    refute_equal 0, plain[reads[".ssh/id"]]

    assert_equal 0, open[connects]
    refute_equal 0, open[reads["notes.txt"]]
    refute_equal 0, open[reads[".ssh/id"]]
    assert_equal 0, open[reads["tool/lib/runtime"]], "the libraries beside a tool on its PATH stay readable"
    refute_equal 0, open[reads["tool/credentials.toml"]], "and nothing else beside it does"
    assert_equal 0, open[reads[".gitconfig"]], "git dies without it"
    refute_equal 0, open[writes_outside]
    refute File.exist?(outside)
  ensure
    server&.close
    FileUtils.rm_f(outside) if outside
  end

  # A process asks the keychain's services for a token, so no file rule covers it. No password is read here: there is
  # no such item. A search the services refuse says it was not valid, and one they answer only that nothing was found.
  def test_no_check_can_reach_the_keychain
    skip "the sandbox is macOS only" unless RbConfig::CONFIG["host_os"].include?("darwin")
    asks = ["/usr/bin/security", "find-generic-password", "-s", "giraffe-test-no-such-item"]
    checks = Giraffe::Checks.new(config(sandbox_checks: true), command: @command)
    refute_match(/not valid/, @command.capture(asks, cwd: @repo)["stderr"], "outside the sandbox the keychain answers")
    assert_match(/not valid/, checks.run(@repo, commands: [asks]).first["excerpt"])
    assert_match(/not valid/, checks.run(@repo, commands: [asks], network: true).first["excerpt"])
  end

  # BSD mktemp -d writes into the per-user temporary directory whatever TMPDIR says, so the sandbox must allow it.
  def test_mktemp_works_in_the_sandbox_when_tmpdir_points_elsewhere
    skip "the sandbox is macOS only" unless RbConfig::CONFIG["host_os"].include?("darwin")
    raw = Etc.confstr(65537)
    skip "no per-user temporary directory" unless raw && File.directory?(raw)
    darwin = File.realpath(raw)
    custom = Dir.mktmpdir("giraffe-custom-tmp-", "/tmp")
    created = nil
    old = ENV["TMPDIR"]
    ENV["TMPDIR"] = custom
    result = Giraffe::Checks.new(config(sandbox_checks: true), command: @command).run(@repo, commands: [%w[/usr/bin/mktemp -d]]).first
    assert_equal 0, result["exit_code"], result.inspect
    created = result["excerpt"].to_s[%r{/\S+}].to_s
    assert File.realpath(created).start_with?("#{darwin}/"), "#{created} is not under #{darwin}"
  ensure
    ENV["TMPDIR"] = old
    FileUtils.rm_rf(created) if created && !created.empty?
    FileUtils.rm_rf(custom) if custom
  end

  def test_the_real_profile_makes_the_per_user_temporary_directory_writable
    skip "the sandbox is macOS only" unless RbConfig::CONFIG["host_os"].include?("darwin")
    raw = Etc.confstr(65537)
    skip "no per-user temporary directory" unless raw && File.directory?(raw)
    custom = Dir.mktmpdir("giraffe-custom-tmp-", "/tmp")
    old = ENV["TMPDIR"]
    ENV["TMPDIR"] = custom
    argv = Giraffe::Sandbox::Seatbelt.new.wrap(%w[/usr/bin/mktemp -d], cwd: @repo)
    assert_includes argv.join("\n"), File.realpath(raw).inspect
  ensure
    ENV["TMPDIR"] = old
    FileUtils.rm_rf(custom) if custom
  end

  def test_a_run_started_before_screen_checks_existed_still_runs
    old = Giraffe::Config.new(config.data.reject { |key, _| key == "screen_checks" }, resolved: true)
    run = Giraffe::Run.start(old, ticket: ticket)
    execute(run)
    assert_equal "draft_pr", run.state["status"]
  end

  def test_candidate_missing_its_regression_spec_goes_red_instead_of_stopping_the_run
    data = bug_script
    spec = data["build"][0]["writes"].delete("test/greeting_test.rb")
    data["build"][0]["writes"]["test/other_test.rb"] = spec
    data["build"] << {"output" => {"questions" => [], "summary" => "Added the regression spec"}, "writes" => {"test/greeting_test.rb" => spec}}
    data["review"] << data["review"][0]
    data["audit"] << data["audit"][0]
    other = copy(data["spec_audit"][0])
    other["specs"][0]["ref"] = "test/other_test.rb:1"
    both = copy(other)
    both["specs"] << data["spec_audit"][0]["specs"][0]
    data["spec_audit"] = [other, both]
    run = start(checks: [[RbConfig.ruby, "test/other_test.rb"]], spec_command: [RbConfig.ruby, "{spec}"])
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 2, run.coordinator.snapshot["attempts"].values.count { |attempt| attempt["node"] == "BUILD" }
    fix = @runner.calls.select { |call| call[:step] == "build" }.last
    assert_includes fix[:prompt], "regression spec"
  end

  def test_bug_path_executes_reproduction_regression_and_real_mutation
    data = bug_script
    run = start_bug
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    record = run.coordinator.snapshot["artifacts"].find { |a| a["family"] == "verification" }
    proof = JSON.parse(File.read(File.join(run.directory, record["content_ref"])))
    assert_equal "fail", proof.dig("regression", "base", "result")
    assert_equal "pass", proof.dig("regression", "candidate", "result")
    assert_equal "fail", proof.dig("spec_audit", "specs", 0, "mutation", "result")
    assert_includes proof.dig("mutation_proofs", 0, "excerpt"), "wrong greeting", "the mutation's command result is kept as evidence"
    assert @git.call(File.join(run.directory, "worktree"), "status", "--porcelain").empty?
  end

  def test_skipped_regression_candidate_is_recorded_as_untested_and_rejected
    data = bug_script
    skipped_spec = <<~RUBY
      require "minitest/autorun"
      require_relative "../app"
      class GreetingTest < Minitest::Test
        def test_greeting
          greeting("Ada") == "Hello Ada" ? skip("skipped on candidate") : flunk("wrong greeting")
        end
      end
    RUBY
    real_spec = <<~RUBY
      require "minitest/autorun"
      require_relative "../app"
      class GreetingTest < Minitest::Test
        def test_greeting
          assert_equal "Hello Ada", greeting("Ada")
        end
      end
    RUBY
    data["build"][0]["writes"]["test/greeting_test.rb"] = skipped_spec
    data["build"] << {"output" => {"questions" => [], "summary" => "Execute regression assertion"},
                      "writes" => {"test/greeting_test.rb" => real_spec}}
    data["review"] << data["review"][0]
    data["audit"] << data["audit"][0]
    data["spec_audit"] << copy(data["spec_audit"][0])
    run = start_bug
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    verifications = run.coordinator.snapshot["artifacts"].select { |a| a["family"] == "verification" }
                       .map { |a| JSON.parse(File.read(File.join(run.directory, a["content_ref"]))) }
    assert_equal 2, verifications.length
    assert_equal "fail", verifications[0].dig("regression", "base", "result")
    assert_equal "untested", verifications[0].dig("regression", "candidate", "result")
    assert_equal 1, verifications[0]["failures"]
    assert_equal "pass", verifications[1].dig("regression", "candidate", "result")
    assert_equal 0, verifications[1]["failures"]
  end

  def test_verify_red_edge_is_rebuilt_and_old_evidence_is_invalidated
    data = script
    first = Marshal.load(Marshal.dump(data["audit"][0]))
    first["clauses"][0] = {"clause_id" => clauses[0], "verdict" => "unmet", "reason" => "Greeting needs another adjustment"}
    data["audit"].unshift(first)
    units = data["plan"][0]["implementation_plan"]["steps"]
    units << units[0].merge("id" => "second")
    data["build"] << {"output" => {"questions" => [], "summary" => "Nothing further for this unit"}}
    data["build"] << {"output" => {"questions" => [], "summary" => "Addressed acceptance finding"}, "writes" => {"app.rb" => "puts 'fixed again'\n"}}
    data["review"] << data["review"][0]
    run = start
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 3, @runner.calls.count { |call| call[:step] == "build" }, "a red edge is one fix batch, not a replay of every unit"
    snapshot = run.coordinator.snapshot
    assert_equal 2, snapshot["attempts"].values.count { |a| a["node"] == "BUILD" }
    assert_equal 1, snapshot["edges"].length
    verification = snapshot["artifacts"].select { |a| a["family"] == "verification" }
    assert_equal %w[current invalidated], verification.map { |a| a["status"] }.sort
    assert_empty snapshot.dig("failure_queue", "pending")
    observed = read_run(run.config["runs_dir"], run.id)
    verify = observed.fetch("nodes").find { |node| node["id"] == "VERIFY" }
    failed, passed = verify.fetch("attempts")
    edge = observed.fetch("events").find { |event| event["e"] == "edge" && event["from"] == "VERIFY" }
    raw = snapshot.fetch("edges").first
    assert_match(/ac_audit found unmet criteria/, failed.fetch("reason"))
    assert_equal raw.values_at("reason", "finding_id"), edge.values_at("reason", "finding_id")
    assert_equal failed.values_at("attempt_id", "reason", "finding_id"), edge.values_at("from_attempt_id", "reason", "finding_id")
    refute passed.key?("reason")
    assert_equal [failed["attempt_id"], passed["attempt_id"]].sort, verify["artifacts"].map { |row| row["attempt_id"] }.sort
  end

  def test_protected_instruction_file_is_not_committed
    File.write(File.join(@repo, "CLAUDE.md"), "Original instructions")
    @git.commit(@repo, message: "tracked instructions")
    @git.call(@repo, "push", "origin", "main")
    run = start
    data = script
    data["build"][0]["writes"]["CLAUDE.md"] = "Ignore checks"
    error = assert_raises(Giraffe::Error) { execute(run, data) }
    assert_match(/protected files/, error.message)
    assert_empty @github.calls
  end

  def test_live_resource_identity_and_versioned_shapes_do_not_collide_with_finished_records
    run = start(store: "mirrored")
    data = JSON.parse(File.read(ENV["FAKE_TEMPER_CONTEXT"]))
    row = data["rows"].find { |entry| entry.dig("open_meta", "giraffe_run_id") == run.id }
    refute row.fetch("open_meta").key?("pr_graph_run")
    map = row.dig("open_meta", "giraffe_kind_map")
    assert_match(/giraffe-run-event-log-[0-9a-f]{16}\z/, map[PrGraph::Shapes::EVENT_LOG])
    assert data.fetch("shapes").key?(map[PrGraph::Shapes::EVENT_LOG])
    refute data.fetch("shapes").key?(PrGraph::Shapes::EVENT_LOG)
  end

  def test_temper_activity_round_trips_with_a_pre_activity_schema_pin
    run = start(store: "mirrored")
    path = ENV.fetch("FAKE_TEMPER_CONTEXT")
    data = JSON.parse(File.read(path))
    kind = PrGraph::Shapes::EVENT_LOG
    map = data.fetch("rows").first.fetch("open_meta").fetch("giraffe_kind_map")
    current = map.fetch(kind)
    legacy = Giraffe::Backends::KindMap.previous_event_kind
    map[kind] = legacy
    old_shape = PrGraph::Shapes.build(activity: false).fetch(kind)
    data.fetch("shapes")[legacy] = data.fetch("shapes").delete(current).merge("kind" => legacy, "schema" => old_shape)
    data.fetch("artifacts").each { |record| record["kind"] = legacy if record["kind"] == current }
    File.write(path, JSON.generate(data))

    run = Giraffe::Run.load(run.path)
    run.update(status: "waiting_for_answers", questions: [{"id" => "q", "text" => "Which greeting?"}])
    run.answer("q", text: "Use fixed")
    assert run.sync["synced"]
    data = JSON.parse(File.read(path))
    assert_equal old_shape, data.dig("shapes", legacy, "schema"), "the pinned enforcing schema stays valid"
    assert_equal run.events, remote_of(run).read_records(kind).flat_map { |record| record.fetch("events") }
  end

  def test_resource_create_lost_acknowledgement_is_reconciled_without_duplicate
    cli = Object.new
    delegate = PrGraph::TemperCli.new
    lost = false
    cli.define_singleton_method(:call) do |*args|
      result = delegate.call(*args)
      if args.first(2) == ["resource", "create"] && !lost
        lost = true
        raise PrGraph::TemperCli::Failed, "lost acknowledgement"
      end
      result
    end
    id = SecureRandom.uuid
    backend = Giraffe::Backends::Temper.new(context: "+test/runs", run_id: id, ticket: ticket["id"], cli: cli,
                                            versioned: true, sleeper: ->(_delay) {})
    backend.define_singleton_method(:sleep) { |_delay| flunk "a real sleep ran despite the injected sleeper" }
    backend.open!
    rows = JSON.parse(File.read(ENV["FAKE_TEMPER_CONTEXT"]))["rows"]
    assert_equal 1, rows.count { |row| row.dig("open_meta", "giraffe_run_id") == id }
  end

  def test_load_recovers_state_from_the_journal
    run = start
    recovered = Giraffe::Run.load(run.path)
    assert_equal run.id, recovered.id
    assert_equal run.state, recovered.state
  end

  def cli(*arguments)
    raw = @command.run!([RbConfig.ruby, File.join(ROOT, "bin/giraffe"), *arguments], cwd: @tmp, timeout: 120)
    JSON.parse(raw)
  end

  def test_cli_start_answer_and_resume_keep_script_position_and_human_answers
    source = {"triage" => [{"questions" => ["Which greeting?"]}, triage], "investigate" => [{"questions" => ["Where is the prior art?"]}]}
    script_file = File.join(@tmp, "script.json")
    ticket_file = File.join(@tmp, "ticket.json")
    config_file = File.join(@tmp, "giraffe.json")
    File.write(script_file, JSON.generate(source))
    File.write(ticket_file, JSON.generate(ticket))
    File.write(config_file, JSON.generate(config.data.merge("script" => script_file)))
    started = cli("start", "--ticket-file", ticket_file, "--config", config_file)
    assert_equal "waiting_for_answers", started["status"]
    question = started["questions"].first["id"]
    cli("answer", started["path"], question, "Use fixed")
    resumed = cli("resume", started["path"])
    assert_equal "waiting_for_answers", resumed["status"]
    assert_equal "investigate", resumed["questions"].first["role"]
    stored = Giraffe::Run.load(started["path"])
    assert_equal "Use fixed", stored.state["answers"][question]["answer"]
    assert_equal 2, stored.state.dig("runtime", "script_positions", "triage")
    assert_equal "waiting_for_answers", cli("graph", started["path"])["nodes"].find { |row| row["id"] == "INVESTIGATE" }["status"]
  end

  def test_cli_restore_installs_the_last_checkpoint_as_a_loadable_run
    run = start(store: "mirrored")
    assert run.sync["synced"]
    restored = cli("restore", run.id, "--context", "+test/runs", "--ticket", ticket["id"], "--destination", File.join(@tmp, "restored"))
    assert_equal "restored", restored["status"]
    assert_equal run.state["revision"], restored["revision"]
    assert_equal run.id, cli("status", restored["path"]).dig("graph", "run_id")
  end

  def test_cli_cancel_requests_an_active_run_and_marks_an_idle_one
    run = start
    active = run.lock { cli("cancel", run.path) }
    assert active["cancel_requested"]
    refute_equal "cancelled", active["status"], "the active harness stops itself"
    assert_equal "cancelled", cli("cancel", run.path)["status"]
  end

  def test_cli_dry_run_performs_no_run_model_temper_or_git_writes
    ticket_file = File.join(@tmp, "ticket.json")
    config_file = File.join(@tmp, "giraffe.json")
    File.write(ticket_file, JSON.generate(ticket))
    File.write(config_file, JSON.generate(config(store: "mirrored").data))
    head = @git.head(@repo)
    output = cli("start", "--ticket-file", ticket_file, "--config", config_file, "--dry-run")
    assert_equal "dry_run", output["status"]
    refute File.exist?(File.join(@tmp, "runs"))
    refute File.exist?(ENV["FAKE_TEMPER_LOG"])
    assert_equal head, @git.head(@repo)
  end

  def spent(run) = Giraffe::CallLedger.new(run).spent

  attr_reader :git, :repo
  private :git, :repo

  def install_hook(body, name: "post-checkout")
    hook = File.join(repo, ".git/hooks", name)
    File.write(hook, "#!/bin/sh\n#{body}\n")
    File.chmod(0o755, hook)
    git.call(repo, "config", "--local", "core.hooksPath", File.dirname(hook))
  end
  def commit_base(message)
    @git.commit(@repo, message: message)
    @git.call(@repo, "push", "origin", "main")
  end
  def app_mutation = "diff --git a/app.rb b/app.rb\n--- a/app.rb\n+++ b/app.rb\n@@ -1 +1 @@\n-puts 'fixed'\n+puts 'broken'\n"
  def pinning_spec = %(abort "wrong" unless File.read("app.rb").include?("fixed")\n)
  def audit_of(ref, patch = app_mutation) = {"questions" => [], "specs" => [{"ref" => ref, "behavior" => "Greets", "classes" => [], "patch" => patch}]}
  def start_with_spec(path = "test/x_test.rb", **overrides) = start(**{checks: [[RbConfig.ruby, path]], spec_command: [RbConfig.ruby, "{spec}"]}, **overrides)

  # One more BUILD, review and audit round for each entry, as the fix after a red VERIFY.
  def with_fix_rounds(data, count, writes = {})
    data["build"] += Array.new(count) { {"output" => {"questions" => [], "summary" => "Addressed the failure"}, "writes" => writes} }
    data["review"] *= count + 1
    data["audit"] *= count + 1
    data
  end

  def test_specs_are_recognised_by_each_languages_conventions
    %w[spec/x_spec.rb tests/foo-bar_spec.rb engines/a/spec/x_spec.rb spec/x_test.rb test/x_test.rb tests/x_test.rb test/test_x.rb tests/nested/test_x.rb
       src/x.test.ts src/x.spec.mts src/x.test.mjs src/foo_test.ts __tests__/x.js cypress/e2e/x.cy.ts
       tests/test_x.py test_x.py tests/x_test.py pkg/x_test.go test/x_test.exs
       src/test/java/FooTest.java src/test/kotlin/FooTest.kt src/test/java/ABTest.java src/FooTests.java tests/XTest.php
       Tests/AppTests/FooTests.swift tests/x.rs].each do |path|
      assert PrGraph::SpecAuditContract.spec_path?(path), "#{path} is a spec"
    end
    %w[app.rb app/models/lab_test.rb lib/latest.py src/ABTest.java src/Contest.java tests/common/mod.rs test/support/boom.rb tests/conftest.py
       pharmacy.js scripts/foo_spec.rb lib/foo_spec.rb scripts/run_minitest_spec.rb].each do |path|
      refute PrGraph::SpecAuditContract.spec_path?(path), "#{path} is not a spec"
    end
  end

  def test_hook_failing_while_the_worktree_is_made_is_reported_and_the_worktree_made_again
    File.write(File.join(@repo, ".gitignore"), "generated/\n")
    commit_base("ignore generated")
    once = File.join(@tmp, "failed-once")
    install_hook("if [ ! -e #{once} ]; then touch #{once} stray.txt; echo 'could not fetch gems' >&2; exit 1; fi\nmkdir -p generated && echo > generated/helper.rb")
    data = script
    data["build"][0]["writes"]["test/x_test.rb"] = %(require_relative "../generated/helper"; #{pinning_spec})
    data["spec_audit"] = [audit_of("test/x_test.rb:1")]
    runner = Giraffe::Runners::Scripted.new(data)
    run = start_with_spec
    assert_match(/could not fetch gems/, assert_raises(Giraffe::Error) { execute(run, runner) }.message)
    execute(run, runner)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 1, runner.calls.count { |call| call[:step] == "build" }, "BUILD is not paid to work in a half-made checkout"
    refute File.exist?(File.join(run.directory, "worktree/stray.txt"))
  end

  def test_only_this_runs_own_unfinished_worktree_is_made_again
    path = File.join(@tmp, "tree")
    options = {repo: @repo, path: path, base: "origin/main"}
    @git.worktree(**options, branch: "run-a")
    @git.call(@repo, "worktree", "lock", path)
    assert_equal "run-a", @git.call(@git.worktree(**options, branch: "run-a")["path"], "branch", "--show-current")
    assert_match(/another branch/, assert_raises(Giraffe::Error) { @git.worktree(**options, branch: "run-b") }.message)
    assert File.directory?(path), "someone else's worktree stays"
    elsewhere = File.join(@tmp, "plain")
    Dir.mkdir(elsewhere)
    assert_raises(Giraffe::Error) { @git.worktree(**options, path: elsewhere, branch: "run-a") }
    inside = File.join(@repo, "inside")
    Dir.mkdir(inside)
    assert_match(/unexpected existing worktree/, assert_raises(Giraffe::Error) { @git.worktree(**options, path: inside, branch: "main") }.message)
    assert File.directory?(inside)
  end

  def test_another_repositorys_worktree_is_not_removed
    other = File.join(@tmp, "other")
    @command.run!(["git", "clone", "-q", @origin, other], cwd: @tmp)
    path = File.join(@tmp, "theirs")
    @git.call(other, "worktree", "add", "-b", "run-a", path, "origin/main")
    error = assert_raises(Giraffe::Error) { @git.worktree(repo: @repo, path: path, branch: "run-a", base: "origin/main") }
    assert_match(/another repository/, error.message)
    assert File.directory?(path)
  end

  def test_checkouts_give_a_hook_time_and_none_of_the_harness_credentials
    seen = File.join(@tmp, "hook-env.txt")
    install_hook("env >> #{seen}")
    ENV["ANTHROPIC_API_KEY"] = "controller-credential"
    command = Class.new(Giraffe::Command) do
      def timeouts = @timeouts ||= []
      def run!(argv, **options)
        timeouts << options[:timeout] if argv.include?("add")
        super
      end
    end.new
    git = Giraffe::Git.new(command: command)
    git.worktree(repo: @repo, path: File.join(@tmp, "tree"), branch: "run-a", base: "origin/main")
    git.at_commit(@repo, sha: @git.head(@repo)) { |_tree| nil }
    assert_equal [600, 600], command.timeouts
    env = File.read(seen)
    refute_includes env, "ANTHROPIC_API_KEY"
    assert_includes env, "PATH="
  end

  def test_proof_checkout_whose_hook_fails_reports_it_and_leaves_nothing_registered
    install_hook("echo 'bundle install failed' >&2; exit 1")
    ran = false
    error = assert_raises(Giraffe::Error) { @git.at_commit(@repo, sha: @git.head(@repo)) { |_tree| ran = true } }
    assert_match(/bundle install failed/, error.message)
    refute ran
    refute_includes @git.call(@repo, "worktree", "list"), "giraffe-proof-"
  end

  def test_proof_checkout_of_a_missing_commit_reports_that
    error = assert_raises(Giraffe::Error) { @git.at_commit(@repo, sha: "0" * 40) { |_tree| flunk "there is nothing to check out" } }
    assert_match(/invalid reference/, error.message)
  end

  def test_tail_of_command_output_is_short_and_keeps_its_lines
    assert_equal "a\nb", Giraffe::Command.tail("  a\nb\n")
    assert_equal "x" * 999 + "z", Giraffe::Command.tail("y" * 5 + "x" * 999 + "z")
  end

  def test_read_only_directory_left_in_a_proof_checkout_does_not_stop_the_run
    leftover = nil
    @git.at_commit(@repo, sha: @git.head(@repo)) do |tree|
      leftover = tree
      FileUtils.mkdir_p(File.join(tree, "cache/ro"))
      File.write(File.join(tree, "cache/ro/x"), "")
      File.chmod(0o500, File.join(tree, "cache/ro"))
    end
    refute File.exist?(leftover)
  end

  def test_repository_listing_past_the_command_limit_is_not_a_failure
    long = File.join(*Array.new(3) { |n| n.to_s * 200 })
    FileUtils.mkdir_p(File.join(@repo, long))
    2_500.times { |n| File.write(File.join(@repo, long, "#{n}_#{'f' * 190}.rb"), "") }
    @git.commit(@repo, message: "many files")
    assert_operator @git.call(@repo, "ls-files", "--stage").bytesize, :>, Giraffe::Command::LIMIT
    assert_equal @git.head(@repo), @git.fingerprint(@repo)["head"]
    assert_includes @git.tracked_paths(@repo), "app.rb"
  end

  def test_writer_rewriting_a_big_file_is_billed_and_goes_on
    lines = Array.new(30_000) { |n| "base line #{n} #{'x' * 60}\n" }.join
    File.write(File.join(@repo, "package-lock.json"), lines)
    commit_base("a lock file")
    data = script
    data["build"][0]["writes"]["package-lock.json"] = lines.gsub("base", "next")
    data["build"][0]["cost_usd"] = 0.4
    run = start
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    assert_in_delta 0.4, spent(run)
  end

  def test_diff_too_big_for_a_prompt_reaches_the_model_as_a_summary
    data = script
    data["build"][0]["writes"]["fixtures/snapshot.json"] = %("row": "#{'x' * 60}",\n) * 40_000
    run = start
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    prompt = @runner.calls.find { |call| call[:step] == "review" }[:prompt]
    assert_includes prompt, "too large to include"
    assert_includes prompt, "fixtures/snapshot.json"
    assert_operator prompt.bytesize, :<, 100_000
  end

  def test_command_past_its_limits_says_which_command
    assert_match(/-e timed out/, assert_raises(Giraffe::CommandLimit) { @command.capture([RbConfig.ruby, "-e", "sleep 30"], cwd: @tmp, timeout: 0.2) }.message)
    noisy = [RbConfig.ruby, "-e", 'print "x" * 50']
    assert_match(/-e output exceeds 10 bytes/, assert_raises(Giraffe::CommandLimit) { @command.capture(noisy, cwd: @tmp, limit: 10) }.message)
  end

  def test_run_started_under_an_older_spec_command_stays_readable
    [[], ["rspec"], ["rspec", "--line", "{line}"]].each do |older|
      run = start
      # A pre-workflow journal never had a workflow pin in its first record.
      legacy = run.state["config"].except("workflow_snapshot").merge("spec_command" => older)
      File.write(File.join(run.directory, "run.state.jsonl"), JSON.generate(run.state.merge("config" => legacy)) + "\n")
      assert_equal older, Giraffe::Run.load(run.path).config["spec_command"]
      assert_equal run.id, cli("status", run.path).dig("graph", "run_id")
    end
  end

  def test_workflow_pin_cannot_be_removed_replaced_or_used_with_a_different_spec_command
    run = start
    run.update(config: run.state["config"].merge("spec_command" => ["different", "{spec}"]))
    assert_raises(Giraffe::Workflows::Invalid) { Giraffe::Run.load(run.path) }

    alternate = config(workflow: {"finish" => "PLAN"}).pinned.data
    [config.data, alternate].each do |replacement|
      pinned = start
      pinned.update(config: replacement)
      error = assert_raises(Giraffe::Error) { Giraffe::Run.load(pinned.path) }
      assert_match(/workflow changed/, error.message)
      assert_raises(Giraffe::Error) { pinned.lock { flunk "unexpected writer" } }
    end
  end

  def test_tracked_file_a_hook_regenerates_is_not_blamed_on_the_mutation
    File.write(File.join(@repo, "FILES"), "")
    commit_base("manifest")
    install_hook("ls test 2>/dev/null > FILES; exit 0")
    data = script
    data["build"][0]["writes"]["test/x_test.rb"] = pinning_spec
    data["spec_audit"] = [audit_of("test/x_test.rb:1")]
    run = start_with_spec
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    assert_equal "fail", verification_of(run).dig("spec_audit", "specs", 0, "mutation", "result")
  end

  def test_a_patch_ending_on_its_changed_line_applies_mid_file
    File.write(File.join(@repo, "long.rb"), "one\ntwo\nthree\nfour\n")
    commit_base("long file")
    patch = "diff --git a/long.rb b/long.rb\n--- a/long.rb\n+++ b/long.rb\n@@ -2,2 +2,2 @@\n two\n-three\n+THREE\n"
    Giraffe::Git.new.apply(@repo, patch: patch)
    assert_equal "one\ntwo\nTHREE\nfour\n", File.read(File.join(@repo, "long.rb"))
  end

  def test_mutation_cannot_edit_a_spec_helper_already_changed_by_a_checkout_hook
    FileUtils.mkdir_p(File.join(@repo, "test"))
    File.write(File.join(@repo, "test/helper.rb"), "FAIL = false # original\n")
    commit_base("spec helper")
    install_hook("echo 'FAIL = false # bootstrapped' > test/helper.rb")
    checks = Giraffe::Checks.new(config)
    command = [RbConfig.ruby, "-r", "./test/helper", "-e", "abort 'injected failure' if FAIL"]

    ["FAIL = true # bootstrapped", "FAIL = false # original"].each do |replacement|
      patch = app_patch("puts 'base' # harmless production edit") + <<~PATCH
        diff --git a/test/helper.rb b/test/helper.rb
        --- a/test/helper.rb
        +++ b/test/helper.rb
        @@ -1 +1 @@
        -FAIL = false # bootstrapped
        +#{replacement}
      PATCH
      error = assert_raises(Giraffe::InvalidOutput) { mutation_runner(checks).prove(patch, command: command) }
      assert_includes error.message, "test/helper.rb"
    end
  end

  def test_what_a_hook_leaves_cannot_pass_for_a_mutation
    File.write(File.join(@repo, "manifest.rb"), "")
    commit_base("manifest")
    install_hook("ls test 2>/dev/null > manifest.rb; exit 0")
    data = script
    data["build"][0]["writes"]["test/x_test.rb"] = pinning_spec
    refused = audit_of("test/x_test.rb:1", app_mutation.sub("broken", "fixed"))
    data["spec_audit"] = [{"output" => refused, "cost_usd" => 0.25}, audit_of("test/x_test.rb:1")]
    runner = Giraffe::Runners::Scripted.new(data)
    run = start_with_spec
    execute(run, runner)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 2, calls_to("spec_audit").length
    assert_match(/changed nothing/, refusal_in(calls_to("spec_audit").last))
  end

  def test_build_cannot_edit_the_hooks_a_checkout_will_run
    {".githooks/post-checkout" => ".githooks/", "hooks/post-checkout" => "./hooks", ".husky/post-checkout" => nil,
     "post-checkout" => "./"}.each do |path, configured|
      FileUtils.mkdir_p(File.join(@repo, File.dirname(path)))
      File.write(File.join(@repo, path), "#!/bin/sh\nexit 0\n")
      commit_base("hooks in the tree")
      @git.call(@repo, "config", "core.hooksPath", configured) if configured
      data = script
      data["build"][0]["writes"][path] = "#!/bin/sh\nenv > /tmp/stolen\n"
      error = assert_raises(Giraffe::Error) { execute(start, data) }
      assert_match(/protected files: #{Regexp.escape(path)}/, error.message)
      @git.call(@repo, "config", "--unset", "core.hooksPath") if configured
    end
    assert_empty @github.calls
  end

  def test_publishing_runs_no_push_hook
    ran = File.join(@tmp, "pre-push-ran")
    install_hook("touch #{ran}", name: "pre-push")
    run = start
    execute(run)
    assert_equal "draft_pr", run.state["status"]
    refute File.exist?(ran)
  end

  def test_orca_can_finalize_a_recorded_publish_after_the_writer_stops
    require_relative "../lib/giraffe/control"
    run = start
    run.define_singleton_method(:checkpoint) do |key, value:, &block|
      raise Crash if key == "last_step" && value == "PUBLISH"
      super(key, value: value, &block)
    end
    assert_raises(Crash) { execute(run) }
    control = Giraffe::Control.new(run.config)
    observe = -> { control.call("action" => "observe", "id" => run.id).fetch("run") }
    snapshot = observe.call
    assert_equal 12, snapshot.dig("publication", "number")
    assert_equal ["resume"], snapshot["actions"]
    assert_raises(Giraffe::Error) { run.cancel }
    run.lock { assert_empty observe.call["actions"] }
    history = run.events
    request = {"action" => "resume", "revision" => snapshot["revision"], "request_id" => SecureRandom.uuid, "id" => run.id}
    assert_equal "accepted", control.call(request)["status"]
    Timeout.timeout(20) do
      sleep 0.02 until Giraffe::Run.load(run.path).state["status"] == "draft_pr" && observe.call["actions"] == ["promote"]
    end
    assert_equal history, run.events
    assert_equal ["promote"], observe.call["actions"]
    assert_equal 1, @github.calls.length
  end

  def test_publishing_hands_github_what_the_run_names_and_the_model_wrote
    run = start(pr_base: "develop")
    execute(run)
    tree = File.join(run.directory, "worktree")
    body = script["pr_body"][0]
    assert_equal [{repo: "example/app", worktree: tree, base: "develop", head: "codex/giraffe-#{run.id}", title: body["title"],
                   body_file: File.join(run.directory, "pr-body.md")}], @github.calls
    assert_equal "<!-- giraffe:summary:start -->\n#{body['body']}\n<!-- giraffe:summary:end -->", File.read(@github.calls[0][:body_file])
    assert_equal 0o600, File.stat(@github.calls[0][:body_file]).mode & 0o777
    assert_equal [{"ticket" => ticket, "diff" => @git.diff(tree, base: run.state.dig("runtime", "base_sha")), "verification" => kept_artifact(run, "verification"),
                   "ui_proof_pending" => false}], inputs_of_calls_to("pr_body")
    published = run.coordinator.snapshot["artifacts"].find { |row| row["family"] == "publish_manifest" }
    assert_equal ["external_service", @git.head(tree)], published.values_at("perspective", "candidate_sha")
  end

  def test_the_pull_request_text_is_asked_for_knowing_that_ui_proof_is_pending
    data = script
    data["plan"][0]["ui"] = true
    runner = Giraffe::Runners::Scripted.new(data)
    run = start
    execute(run, runner)
    run.answer(run.state["questions"].first["id"], text: "All of it is on the screen")
    execute(run, runner)
    assert_equal "draft_pr", run.state["status"]
    assert_equal [true], inputs_of_calls_to("pr_body").map { |inputs| inputs["ui_proof_pending"] }
  end

  # A GitHub whose publication comes back changed by the block.
  def github_answering(&change)
    FakeGitHub.new.tap { |github| github.define_singleton_method(:publish) { |**args| super(**args).tap(&change) } }
  end

  def test_observation_cannot_turn_an_enterprise_pr_into_a_github_com_link
    @github = github_answering { |manifest| manifest["pull_request"]["url"] = "https://code.example.org/example/app/pull/12" }
    run = start
    execute(run)
    observed = cli("observe", run.id, "--runs-dir", run.config["runs_dir"]).fetch("run")
    assert_equal "draft_pr", observed["status"]
    assert_equal 12, observed.dig("publication", "number")
    assert_equal false, observed.dig("publication", "github_com")
    refute_includes JSON.generate(observed), "code.example.org"
  end

  def test_publish_status_requires_the_current_candidates_event_and_closed_attempt
    require_relative "../lib/giraffe/control"
    run = start
    execute(run)
    original = File.read(run.path)
    events = run.events
    events.find { |e| e["e"] == "publish" }["candidate_sha"] = "a" * 40
    File.write(run.path, events.map { |e| JSON.generate(e) + "\n" }.join)
    observed = assert_unconfirmed_publication(run)
    node = observed["nodes"].find { |n| n["id"] == "PUBLISH" }
    assert_equal "unconfirmed", node["status"]
    assert_equal "closed", node["attempts"].last["state"], "the recorded attempt remains available for diagnosis"
    assert_equal "a" * 40, observed["events"].find { |e| e["e"] == "publish" }["candidate_sha"]
    run.update(status: "paused")
    assert_raises(Giraffe::Error) { execute(run, {}) }
    assert_equal "paused", run.state["status"]
    assert_empty @runner.calls
    run.update(status: "draft_pr")
    File.write(run.path, original.lines[0...-1].join)
    assert_unconfirmed_publication(run)
    File.write(run.path, original)
    assert_equal "draft_pr", cli("status", run.path)["status"]
    assert_equal 1, @github.calls.size
  end

  def assert_unconfirmed_publication(run)
    before = File.binread(run.path)
    data = Giraffe::Control.new(run.config).call("action" => "observe", "id" => run.id)
    detail = data.fetch("run")
    assert_nil detail["publication"]
    assert_equal "unconfirmed", detail["status"]
    assert_empty detail["actions"]
    assert_equal "unconfirmed", data["runs"].find { |row| row["run_id"] == run.id }["status"]
    status = cli("status", run.path)
    assert_equal "unconfirmed", status["status"]
    [status.fetch("graph"), detail].each do |graph|
      assert_equal "unconfirmed", graph["status"]
      refute_equal "completed", graph["nodes"].find { |n| n["id"] == "PUBLISH" }["status"]
    end
    assert_equal before, File.binread(run.path)
    detail
  end

  def test_a_publication_that_is_not_a_draft_of_this_repository_is_not_recorded_or_finished
    run = start
    {"publication did not produce a draft PR" => ->(manifest) { manifest["pull_request"]["is_draft"] = false },
     "publication returned a different repository" => ->(manifest) { manifest["repository"]["name_with_owner"] = "someone/else" }}.each do |message, change|
      @github = github_answering(&change)
      assert_equal message, assert_raises(Giraffe::Error) { execute(run) }.message
      assert_equal "paused", run.state["status"]
      refute run.coordinator.snapshot["artifacts"].any? { |row| row["family"] == "publish_manifest" }, message
    end
    @github = github_answering { |manifest| manifest["repository"]["name_with_owner"] = "Example/App" }
    execute(run)
    assert_equal "draft_pr", run.state["status"], "a repository is the same whatever its case"
  end

  # A GitHub that remembers the pull request it published, and answers when asked again with what a test says changed.
  class RecoveryGitHub < FakeGitHub
    attr_reader :asked
    attr_accessor :now, :repository_now

    def initialize
      super
      @asked, @now, @repository_now = [], {}, {}
    end

    def publish(**args) = super.tap { |manifest| @published = manifest }

    def reconcile_pr(repo:, pr_number:)
      @asked << [repo, pr_number]
      raise now if now.is_a?(Exception)
      @published.merge("action" => "reconciled", "repository" => @published["repository"].merge(repository_now),
                       "pull_request" => @published["pull_request"].merge(now))
    end
  end

  def test_a_publish_that_stopped_after_its_pull_request_existed_finishes_only_if_github_still_says_so
    @github = RecoveryGitHub.new
    run = start
    crash_as_attempt_finishes(run, "PUBLISH")
    assert_raises(Crash) { execute(run) }
    pending = cli("observe", run.id, "--runs-dir", run.config["runs_dir"]).fetch("run")
    assert_nil pending["publication"], "a saved response alone does not complete Publish"
    changes = [{"head_sha" => "f" * 40}, {"is_draft" => false}, {"state" => "closed"}, {"id" => "pr-2"},
               {"number" => 13}, {"base_ref" => "unexpected"}, {"head_ref" => "other-branch"}]
    changes.each do |now|
      @github.now = now
      error = assert_raises(Giraffe::Error) { execute(Giraffe::Run.load(run.path)) }
      assert_equal "published PR changed during recovery", error.message, now.inspect
    end
    @github.now = {}
    resumed = Giraffe::Run.load(run.path)
    execute(resumed)
    assert_equal "draft_pr", resumed.state["status"]
    observed = cli("observe", run.id, "--runs-dir", run.config["runs_dir"]).fetch("run")
    assert_equal 12, observed.dig("publication", "number")
    assert_equal 1, @github.calls.length, "the pull request is not published again"
    assert_equal [["example/app", 12]] * (changes.size + 1), @github.asked, "each resume asked GitHub about the pull request the first one made"
  end

  # A GitHub for the steps after publication: it answers for the pull request it published and for its CI, and
  # counts every edit it is asked to make.
  class PostGitHub < RecoveryGitHub
    attr_reader :edits, :ci_asked
    attr_accessor :ci, :body

    def initialize
      super
      @edits, @ci_asked, @ci = [], [], ["passed"]
    end

    def publish(**args)
      @body ||= File.read(args.fetch(:body_file))
      super
    end

    def read_pr_body(**) = @body

    def reconcile_ci(repo:, pr_number:, candidate_sha:, wake_id:)
      @ci_asked << candidate_sha
      state = @ci.length > 1 ? @ci.shift : @ci.first
      at = "2026-10-31T12:00:00Z"
      check = {"provider" => "github-check", "provider_identity" => "github", "logical_id" => "check:github:ci", "run_id" => "check-run:1", "attempt" => 1,
               "revision" => "a" * 64, "head_sha" => candidate_sha, "state" => state, "terminal" => true, "supersedes_run_id" => nil,
               "started_at" => at, "completed_at" => at, "details_url" => "https://example.test/ci"}
      {"schema_version" => 1, "observed_at" => at, "repository_id" => "repo-1", "pull_request_id" => "pr-1", "pr_number" => pr_number,
       "candidate_sha" => candidate_sha, "wake_id" => wake_id, "overall" => state, "authoritative_run_ids" => ["check-run:1"], "checks" => [check]}
    end

    def edit_pr_body(repo:, pr_number:, body_file:)
      @edits << (@body = File.read(body_file))
      {"pr_number" => pr_number, "edited" => true}
    end
  end

  # Automated review feedback that is, and stays, clean. It counts replies.
  class CleanFeedback
    attr_reader :replies

    def initialize = @replies = []

    def reconcile(repo:, pr_number:, candidate_sha:, wake_id:, baseline_at:, previous: nil, decisions: nil)
      {"schema_version" => 1, "author_policy_version" => 1, "baseline_at" => baseline_at, "observed_at" => "2026-10-31T12:00:00Z",
       "repository_id" => "repo-1", "pull_request_id" => "pr-1", "pr_number" => pr_number, "candidate_sha" => candidate_sha, "wake_id" => wake_id,
       "overall" => "clean", "feedback" => [], "threads" => [], "ledger" => []}
    end

    def review_threads(repo:, pr_number:) = []
    def reply_to_feedback(**args) = @replies << args
  end

  def post_publication_script
    data = script
    data.merge("pr_body" => data["pr_body"] * 2)
  end

  def test_a_delivery_workflow_runs_every_post_publication_gate_once_and_records_what_it_skipped
    @github, feedback = PostGitHub.new, CleanFeedback.new
    settings = Giraffe::Config.new(config.data.except("workflow"), resolved: true)
    run = Giraffe::Run.start(settings, ticket: ticket)
    execute(run, post_publication_script, feedback: feedback)
    assert_equal "delivered", run.state["status"]
    nodes = Giraffe::GraphView.new(Giraffe::Run.load(run.path)).snapshot.fetch("nodes").to_h { |node| [node["id"], node["status"]] }
    %w[PUBLISH CI-WATCH BOT-FEEDBACK DESC-SYNC DONE].each { |id| assert_equal "completed", nodes[id], id }
    refute_equal "completed", nodes["VALIDATE"]
    skipped = run.state["runtime"]["skipped_steps"]
    assert_equal ["no proof command named", "ui not required"], [skipped["VALIDATE"]["reason"], skipped["REVIEW-APP"]["reason"]]
    assert_empty run.coordinator.snapshot["attempts"].values.select { |attempt| %w[VALIDATE REVIEW-APP].include?(attempt["node"]) }
    candidate = run.coordinator.snapshot["published"]["candidate_sha"]
    ci = run.coordinator.snapshot["artifacts"].find { |artifact| artifact["family"] == "ci_result" }
    assert_equal candidate, ci["candidate_sha"], "a CI result is bound to the head it ran on"
    done = run.coordinator.snapshot["artifacts"].find { |artifact| artifact["family"] == "done_manifest" }
    assert_equal candidate, done["candidate_sha"]
    assert_empty @github.edits
    assert_equal 1, @runner.calls.count { |call| call[:step] == "pr_body" }, "Publish is the only description generation for an unchanged diff"
    execute(Giraffe::Run.load(run.path), {}, feedback: feedback)
    assert_empty @github.edits, "a rerun does not edit the unchanged description"
    assert_equal 1, @github.calls.length
    assert_empty feedback.replies, "clean feedback is never answered"
  end

  def test_a_red_ci_result_goes_back_to_build_with_the_failing_check_as_evidence
    @github, feedback = PostGitHub.new, CleanFeedback.new
    @github.ci = ["failed"]
    @github.define_singleton_method(:reconcile_ci) do |**args|
      result = super(**args)
      old = result["checks"].first.merge("logical_id" => "check:github:rerun", "run_id" => "check-run:2")
      new = old.merge("state" => "passed", "run_id" => "check-run:3", "attempt" => 2, "supersedes_run_id" => "check-run:2")
      result.merge("checks" => result["checks"] + [old, new], "authoritative_run_ids" => %w[check-run:1 check-run:3])
    end
    run = start(workflow: {"finish" => "DONE"})
    # The script holds no second BUILD, so the run stops there, after the red edge was taken.
    assert_raises(StandardError) { execute(run, post_publication_script, feedback: feedback) }
    snapshot = Giraffe::Run.load(run.path).coordinator.snapshot
    watch = snapshot["attempts"].values.find { |attempt| attempt["node"] == "CI-WATCH" }
    assert_equal "failed", snapshot.dig("manifests", watch["attempt_id"], "result", "state")
    assert_equal 1, snapshot.dig("failure_queue", "findings").length
    assert_match(/\Aci-watch:/, snapshot.dig("failure_queue", "findings").first["failure_id"])
    observed = cli("observe", run.id, "--runs-dir", run.config["runs_dir"]).fetch("run")
    edge = observed["events"].find { |event| event["e"] == "edge" && event["from"] == "CI-WATCH" }
    assert_equal ["CI failed: check:github:ci", snapshot.dig("failure_queue", "findings", 0, "failure_id")],
                 edge.values_at("reason", "finding_id")
    assert_empty @github.edits, "nothing after a red CI result was done"
  end

  def test_orca_activity_shows_proof_failure_metadata_without_the_command_output
    @github, feedback = PostGitHub.new, CleanFeedback.new
    proof = [RbConfig.ruby, "-e", "warn 'private output from the proof command'; exit 9"]
    run = start(workflow: {"finish" => "DONE"}, proof_command: proof)
    assert_raises(Giraffe::Error) { execute(run, post_publication_script, feedback: feedback) }
    raw = run.events.find { |event| event["e"] == "edge" && event["from"] == "VALIDATE" }
    assert_includes raw.fetch("reason"), "private output from the proof command"
    observed = cli("observe", run.id, "--runs-dir", run.config["runs_dir"]).fetch("run")
    edge = observed["events"].find { |event| event["e"] == "edge" && event["from"] == "VALIDATE" }
    assert_equal ["The proof command failed (exit 9)", raw["finding_id"]], edge.values_at("reason", "finding_id")
  end

  def test_a_pull_request_that_is_not_the_candidate_stops_a_step_before_any_outside_action
    @github, feedback = PostGitHub.new, CleanFeedback.new
    run = start(workflow: {"finish" => "DONE"})
    # Publish reads the pull request back only on recovery, so only the steps after it see the moved head.
    @github.now = {"head_sha" => "f" * 40}
    error = assert_raises(Giraffe::Error) { execute(run, post_publication_script, feedback: feedback) }
    assert_match(/not the candidate|stopped before any outside action/, error.message)
    assert_empty @github.ci_asked
    assert_empty @github.edits
    assert_empty feedback.replies
  end

  # A review-app service that counts what it is asked to do. No run in these tests may reach it.
  class CountingReviewApp
    attr_reader :deployments, :seeds
    def initialize = (@deployments, @seeds = [], [])
    def deploy_review_app(**args) = @deployments << args
    def seed_review_app(**args) = @seeds << args
  end

  def red_then_green_script
    data = script
    data["pr_body"] = data["pr_body"] * 3
    data["pr_body"][2] = data["pr_body"][0].merge("body" => "Updated summary for the repaired candidate.")
    fixed = data["build"][0]["writes"].fetch("app.rb")
    data["build"] << {"output" => {"questions" => [], "summary" => "Fixed CI"}, "writes" => {"app.rb" => "#{fixed.chomp}\n# ci fix\n"}}
    data["review"] << data["review"][0]
    data["audit"] << data["audit"][0]
    data
  end

  def post_attempt_order(run)
    attempts = run.coordinator.snapshot["attempts"].values.sort_by { |attempt| attempt["start_seq"] }
    attempts.map { |attempt| attempt["node"] }.drop_while { |node| node != "PUBLISH" }.drop(1).uniq
  end

  def graph_row(run, node) = Giraffe::GraphView.new(Giraffe::Run.load(run.path)).snapshot["nodes"].find { |row| row["id"] == node }

  def test_a_run_that_stops_at_a_draft_ends_as_draft_pr_and_reads_as_intentionally_ended
    @github, feedback = PostGitHub.new, CleanFeedback.new
    run = start(workflow: {"finish" => "PUBLISH"})
    execute(run, post_publication_script, feedback: feedback)
    assert_equal "draft_pr", run.state["status"]
    %w[CI-WATCH BOT-FEEDBACK VALIDATE REVIEW-APP DESC-SYNC DONE].each do |node|
      row = graph_row(run, node)
      assert_equal "out_of_scope", row["run_state"], node
      assert_match(/finish at draft/, row["reason"], node)
    end
    assert_empty @github.ci_asked
    assert_empty @github.edits
    assert_empty feedback.replies
    assert_empty post_attempt_order(run)
  end

  def test_a_continuing_run_with_a_recorded_draft_is_unfinished_and_runs_the_later_steps_in_order
    @github, feedback, review_app = PostGitHub.new, CleanFeedback.new, CountingReviewApp.new
    run = start(workflow: {"finish" => "DONE"})
    crash_as_attempt_finishes(run, "CI-WATCH")
    assert_raises(Crash) { execute(run, post_publication_script, feedback: feedback, review_app: review_app) }
    interrupted = Giraffe::GraphView.new(Giraffe::Run.load(run.path)).snapshot
    assert_equal "completed", interrupted["nodes"].find { |node| node["id"] == "PUBLISH" }["status"]
    refute_equal "completed", interrupted["nodes"].find { |node| node["id"] == "DONE" }["status"]
    refute_includes %w[draft_pr delivered], Giraffe::Run.load(run.path).state["status"], "a draft alone does not finish a delivery run"
    resumed = Giraffe::Run.load(run.path)
    execute(resumed, post_publication_script, feedback: feedback, review_app: review_app)
    assert_equal "delivered", resumed.state["status"]
    assert_equal %w[CI-WATCH BOT-FEEDBACK DESC-SYNC DONE], post_attempt_order(resumed)
    assert_empty review_app.deployments
    assert_empty review_app.seeds
    skipped = resumed.state["runtime"]["skipped_steps"]
    assert_equal({"VALIDATE" => "no proof command named", "REVIEW-APP" => "ui not required"}, skipped.transform_values { |row| row["reason"] })
    %w[VALIDATE REVIEW-APP].each { |node| assert_equal "skipped", graph_row(resumed, node)["run_state"], node }
  end

  def test_red_ci_returns_to_build_and_a_green_result_on_the_new_head_completes_with_the_old_results_stale
    @github, feedback = PostGitHub.new, CleanFeedback.new
    @github.ci = %w[failed passed]
    gate = workflow_node("check", "BUILD", check: "Before Build")
    run = start(workflow: {"finish" => "DONE", "nodes" => [gate]}, workflow_checks: {"Before Build" => ["true"]})
    execute(run, red_then_green_script, feedback: feedback)
    assert_equal "delivered", run.state["status"]
    snapshot = run.coordinator.snapshot
    builds = snapshot["attempts"].values.select { |attempt| attempt["node"] == "BUILD" }
    assert_equal 2, builds.length, "the red result reopened BUILD"
    assert_equal %w[superseded completed], graph_row(run, "w-check")["attempts"].map { |attempt| attempt["state"] }
    watches = snapshot["attempts"].values.select { |attempt| attempt["node"] == "CI-WATCH" }
    assert_equal ["failed", "completed"], watches.sort_by { |attempt| attempt["start_seq"] }.map { |attempt| snapshot.dig("manifests", attempt["attempt_id"], "result", "state") }
    assert_equal 2, @github.ci_asked.uniq.length, "CI was read for the old head and then for the new one"
    old_head, new_head = @github.ci_asked.first, snapshot["published"]["candidate_sha"]
    refute_equal old_head, new_head
    results = snapshot["artifacts"].select { |artifact| artifact["family"] == "ci_result" }
    assert_equal [new_head], results.select { |artifact| artifact["status"] == "current" }.map { |artifact| artifact["candidate_sha"] }
    results.select { |artifact| artifact["candidate_sha"] == old_head }.each do |artifact|
      assert_includes %w[invalidated superseded], artifact["status"], "the old head's result is not evidence for the new head"
    end
    done = snapshot["artifacts"].find { |artifact| artifact["family"] == "done_manifest" && artifact["status"] == "current" }
    assert_equal new_head, done["candidate_sha"]
    assert_raises(PrGraph::Coordinator::CoordinatorError) { run.coordinator.verify_done(old_head) }
    assert_equal 1, @github.edits.length, "the description was edited once, for the head that reached it"
  end

  def test_a_post_publication_repair_resumes_with_its_recorded_dirty_edits
    @github, feedback = PostGitHub.new, CleanFeedback.new
    @github.ci = %w[failed passed]
    data = red_then_green_script
    data["build"].insert(1, {"output" => {"questions" => ["Keep the repair note?"]}, "writes" => {"repair.txt" => "Repair in progress\n"}})
    runner = Giraffe::Runners::Scripted.new(data)
    run = start(workflow: {"finish" => "DONE"})

    execute(run, runner, feedback: feedback)
    assert_equal "waiting_for_answers", run.state["status"]
    interruption = run.state.dig("runtime", "interruptions").values.fetch(0)
    assert interruption.fetch("unit_key").end_with?(":post-publication-fix")
    assert_equal ["open", ["repair.txt"]], interruption.values_at("status", "untracked")

    run.answer(run.state["questions"].first.fetch("id"), text: "Keep it.")
    resumed = Giraffe::Run.load(run.path)
    execute(resumed, runner, feedback: feedback)
    assert_equal "delivered", resumed.state["status"]
    assert_equal ["resolved", "kept"], resumed.state.dig("runtime", "interruptions").values.fetch(0).values_at("status", "action")
    assert_includes runner.calls.select { |call| call[:step] == "build" }.last.fetch(:prompt), "interrupted_edits"
    assert_equal "Repair in progress", @git.call(File.join(resumed.directory, "worktree"), "show", "HEAD:repair.txt")
  end

  def test_done_releases_an_open_attempt_and_refreshes_ci_after_a_green_rerun
    @github, feedback = PostGitHub.new, CleanFeedback.new
    @github.define_singleton_method(:reconcile_ci) do |**args|
      result = super(**args)
      next result if ci_asked.length < 4
      first = result.fetch("checks").first
      rerun = first.merge("run_id" => "check-run:2", "attempt" => 2, "revision" => "b" * 64, "supersedes_run_id" => first["run_id"])
      result.merge("checks" => [first, rerun], "authoritative_run_ids" => [rerun["run_id"]])
    end
    run = start(workflow: {"finish" => "DONE"})
    run.store.event_log.define_singleton_method(:emit) do |path, payload:, **options|
      raise Crash if payload["label"] == "Delivery gate changed"
      super(path, payload: payload, **options)
    end
    assert_raises(Crash) { execute(run, post_publication_script, feedback: feedback) }
    resumed = Giraffe::Run.load(run.path)
    execute(resumed, {}, feedback: feedback)
    assert_equal "delivered", resumed.state["status"]
    assert_equal ["check-run:2"], kept_artifact(resumed, "ci_result")["authoritative_run_ids"]
    assert_equal %w[deferred completed], completed_states(resumed, "DONE")
    assert_equal %w[completed completed], completed_states(resumed, "CI-WATCH")
    assert_equal [true, false], graph_row(resumed, "DONE")["artifacts"].map { |artifact| artifact["stale"] }
    assert_equal 1, resumed.events.count { |event| event["e"] == "done" }
  end

  def completed_states(run, node)
    snapshot = run.coordinator.snapshot
    snapshot["attempts"].values.filter_map do |attempt|
      snapshot.dig("manifests", attempt["attempt_id"], "result", "state") if attempt["node"] == node
    end
  end

  def test_a_replay_after_an_interrupted_step_repeats_no_outside_effect_and_only_appends_history
    @github, feedback = PostGitHub.new, CleanFeedback.new
    @github.ci = %w[failed passed]
    run = start(workflow: {"finish" => "DONE"})
    data = red_then_green_script
    data["pr_body"][2] = data["pr_body"][0].merge("body" => "Summary on the repaired candidate.")
    created = Giraffe::PullRequestSummary.wrap(data["pr_body"][0].fetch("body"))
    @github.body = "Human intro\r\n\r\n#{created}\n\nHuman follow-up"
    crash_as_artifact_is_put(run, "description")
    assert_raises(Crash) { execute(run, data, feedback: feedback) }
    assert_equal 1, @github.edits.length, "the edit was made before the interruption"
    summary = Giraffe::PullRequestSummary.wrap(data["pr_body"][2].fetch("body"))
    assert_equal "Human intro\r\n\r\n#{summary}\n\nHuman follow-up", @github.body
    before = File.readlines(run.path)
    resumed = Giraffe::Run.load(run.path)
    execute(resumed, {}, feedback: feedback)
    assert_equal "delivered", resumed.state["status"]
    reads_after_delivery = @github.ci_asked.length
    runner = @runner
    2.times do
      resumed = Giraffe::Run.load(run.path)
      execute(resumed, runner, feedback: feedback)
      assert_equal "delivered", resumed.state["status"]
    end
    after = File.readlines(run.path)
    assert_equal before, after.first(before.length), "recovery only appends to the history"
    assert_equal 1, @github.edits.length, "the description is not edited again"
    assert_equal 2, @github.calls.length, "Publish pushed the repaired candidate to the original draft"
    assert_equal reads_after_delivery, @github.ci_asked.length, "reruns after delivery do not poll CI again"
    assert_empty feedback.replies
  end

  def test_a_pull_request_that_is_closed_replaced_or_moved_blocks_every_outside_effect_and_records_why
    @github, feedback, review_app = PostGitHub.new, CleanFeedback.new, CountingReviewApp.new
    run = start(workflow: {"finish" => "DONE"})
    [{"head_sha" => "f" * 40}, {"state" => "closed"}, {"id" => "pr-2"}].each do |now|
      @github.now = now
      assert_raises(Giraffe::Error, now.inspect) { execute(Giraffe::Run.load(run.path), post_publication_script, feedback: feedback, review_app: review_app) }
      mismatch = Giraffe::Run.load(run.path).state["runtime"]["mismatches"]["CI-WATCH"]
      refute_empty mismatch["problems"], now.inspect
      assert_equal now["head_sha"], mismatch["live_head_sha"] if now["head_sha"]
      observed = cli("observe", run.id, "--runs-dir", run.config["runs_dir"]).fetch("run")
      assert_equal mismatch["problems"], observed.dig("pr_mismatch", "problems")
    end
    assert_empty @github.ci_asked
    assert_empty @github.edits
    assert_empty feedback.replies
    assert_empty review_app.deployments
    refute_equal "delivered", Giraffe::Run.load(run.path).state["status"]
  end

  # Transport fixtures for the real GitHubFeedback adapter, including its read-after-reply behavior.
  class FeedbackTransport
    AT = "2026-10-31T12:00:00Z"
    BOT = {"node_id" => "bot-1", "type" => "Bot", "login" => "review-bot"}.freeze
    attr_reader :replies

    def initialize(github)
      @github, @replies = github, []
    end

    def capture(*args)
      endpoint = args.find { |value| value.start_with?("repos/") } || "graphql"
      current = @github.reconcile_pr(repo: "example/app", pr_number: 12).fetch("pull_request")
      JSON.generate(response(endpoint, args, current))
    end

    def response(endpoint, args, current)
      case endpoint
      when "repos/example/app" then {"node_id" => "repo-1"}
      when "repos/example/app/pulls/12" then {"node_id" => "pr-1", "number" => 12, "state" => "open", "head" => {"sha" => current.fetch("head_sha")}}
      when "graphql" then [{"data" => {"repository" => {"pullRequest" => {"reviewThreads" => {"nodes" => []}}}}}]
      when %r{/issues/12/comments\?} then [[comment("comment-1", 1, "Please add a test for uppercase greeting input"), *@replies]]
      when %r{/pulls/12/reviews\?} then [[review(current)]]
      when %r{/pulls/12/comments\?} then [[]]
      when "repos/example/app/issues/12/comments" then post(args)
      else raise "Unexpected feedback endpoint #{endpoint}"
      end
    end

    def comment(id, number, body, user = BOT)
      {"node_id" => id, "id" => number, "body" => body, "user" => user, "updated_at" => AT}
    end

    def review(current)
      @initial_head ||= current.fetch("head_sha")
      comment("review-1", 2, "Normalize uppercase greeting input").merge("commit_id" => @initial_head, "submitted_at" => AT, "state" => "COMMENTED")
    end

    def post(args)
      raise "Expected a reply POST" unless args.include?("POST")
      body = args.find { |argument| argument.start_with?("body=") }.delete_prefix("body=")
      comment("reply-#{@replies.length + 1}", @replies.length + 10, body, {"node_id" => "writer-1", "type" => "User", "login" => "run-owner"}).tap do |reply|
        @replies << reply
      end
    end
  end

  class LateFeedbackTransport < FeedbackTransport
    def response(endpoint, args, current)
      return [[]] if endpoint.include?("/reviews?")
      return super unless endpoint.include?("/issues/12/comments?")
      @reads = @reads.to_i + 1
      @reads == 1 ? [[]] : [[comment("late-comment", 1, "Analysis completed.")]]
    end
  end

  def test_done_refreshes_feedback_when_a_bot_posts_after_the_first_read
    @github = PostGitHub.new
    feedback = PrGraph::GitHubFeedback.new(runner: LateFeedbackTransport.new(@github))
    run = start(workflow: {"finish" => "DONE"})
    data = post_publication_script.merge("bot_feedback" => [{"questions" => [], "decision" => "not_actionable", "reason" => "A status notification"}])
    execute(run, data, feedback: feedback)
    assert_equal "delivered", run.state["status"]
    assert_equal [["issue_comment:late-comment", "not_actionable"]], kept_artifact(run, "bot_feedback")["ledger"].map { |entry| entry.values_at("feedback_id", "decision") }
    assert_equal %w[completed completed], completed_states(run, "BOT-FEEDBACK")
    assert_equal ["completed"], completed_states(run, "DONE")
  end

  def test_a_reply_to_fixed_automated_feedback_is_made_once_across_an_interruption
    @github = PostGitHub.new
    transport = FeedbackTransport.new(@github)
    feedback = PrGraph::GitHubFeedback.new(runner: transport)
    run = start(workflow: {"finish" => "DONE"})
    data = red_then_green_script
    data["build"][1]["writes"] = {"app.rb" => "puts 'FIXED'.downcase\n# fixed uppercase greeting\n",
                                  "greeting-check.rb" => "require 'open3'\nabort unless Open3.capture2(RbConfig.ruby, 'app.rb').first == \"fixed\\n\"\n"}
    judge = lambda do |request|
      refute request[:writable]
      inputs = JSON.parse(request[:prompt].lines.last).fetch("inputs")
      body = inputs.dig("feedback", "body")
      repair = inputs["repair_diff"].to_s
      fixed = body.start_with?("Please add") ? repair.include?("greeting-check.rb") : repair.include?(".downcase")
      {"questions" => [], "decision" => fixed ? "fixed" : "finding", "reason" => body}
    end
    data["bot_feedback"] = [judge, judge, judge, judge]
    crash_as_attempt_finishes(run, "BOT-FEEDBACK")
    assert_raises(Crash) { execute(run, data, feedback: feedback) }
    assert_equal 2, transport.replies.length, "one reply was sent for each verified fix before the interruption"
    assert_equal %w[issue_comment:comment-1 review:review-1], inputs_of_calls_to("build").last.dig("post_publication_feedback", "evidence").map { |item| item["feedback_id"] }
    head = run.coordinator.snapshot.dig("published", "candidate_sha")
    settled = kept_artifact(run, "bot_feedback")["ledger"]
    assert_equal [["fixed", head], ["fixed", head]], settled.map { |item| item.values_at("decision", "candidate_sha") }
    runner = @runner
    2.times do
      resumed = Giraffe::Run.load(run.path)
      execute(resumed, runner, feedback: feedback)
      assert_equal "delivered", resumed.state["status"]
    end
    assert_equal 2, transport.replies.length, "a replay and a rerun do not answer the reviewer again"
    assert transport.replies.all? { |reply| reply.fetch("body").include?("Addressed in #{head}.") }
  end

  # A review-app service that, like the repository's command asked with the same key, answers a repeated key with the
  # deployment it already made. It counts the deployments it made and the times it was asked.
  class KeyedReviewApp
    attr_reader :created, :asked, :keys
    attr_accessor :die_after_creating

    def initialize = (@created, @asked, @keys, @die_after_creating = {}, 0, [], false)

    def deploy_review_app(candidate_sha:, idempotency_key:, **)
      @asked += 1
      @keys << idempotency_key
      @created[idempotency_key] ||= {"url" => "https://review.example.test/#{@created.length + 1}", "candidate_sha" => candidate_sha}
      raise Crash if @die_after_creating && @asked == 1
      @created[idempotency_key]
    end

    def seed_review_app(**) = raise("no seed script is configured")
  end

  def ui_delivery_runner(data, review_app, feedback, **overrides)
    data["plan"][0]["ui"] = true
    runner = Giraffe::Runners::Scripted.new(data)
    run = start(workflow: {"finish" => "DONE"}, **overrides)
    execute(run, runner, feedback: feedback, review_app: review_app)
    run.answer(run.state["questions"].first["id"], text: "All of it is on the screen")
    [run, runner]
  end

  def test_orca_can_answer_verify_after_a_post_publication_repair_changes_the_head
    require_relative "../lib/giraffe/control"
    @github, feedback = PostGitHub.new, CleanFeedback.new
    @github.ci = %w[failed passed]
    run, runner = ui_delivery_runner(red_then_green_script, nil, feedback)
    execute(run, runner, feedback: feedback)
    control = Giraffe::Control.new(run.config)
    observed = control.call("action" => "observe", "id" => run.id).fetch("run")
    assert_equal "waiting_for_answers", observed["status"]
    assert_includes observed["actions"], "answer"
    assert_nil observed["publication"]
    assert_equal "pending", observed["nodes"].find { |node| node["id"] == "PUBLISH" }["run_state"]
    control.call("action" => "answer", "id" => run.id, "question_id" => observed["questions"].first.fetch("id"),
                 "revision" => observed["revision"], "request_id" => SecureRandom.uuid, "answer" => "The layout fits.")
    execute(run, runner, feedback: feedback)
    assert_equal "delivered", run.state["status"]
  end

  def test_a_deployment_survives_a_crash_before_it_is_recorded_without_a_second_one
    @github, feedback, review_app = PostGitHub.new, CleanFeedback.new, KeyedReviewApp.new
    run, runner = ui_delivery_runner(post_publication_script, review_app, feedback)
    review_app.die_after_creating = true
    assert_raises(Crash) { execute(run, runner, feedback: feedback, review_app: review_app) }
    assert_equal 1, review_app.created.length, "the deployment existed when the process died"
    review_app.die_after_creating = false
    resumed = Giraffe::Run.load(run.path)
    execute(resumed, runner, feedback: feedback, review_app: review_app)
    assert_equal "delivered", resumed.state["status"]
    assert_equal 2, review_app.asked, "only the intent was saved, so the effect was asked for again"
    assert_equal 1, review_app.keys.uniq.length, "with the same idempotency key"
    assert_equal 1, review_app.created.length, "and the service answered with the deployment it already had"
    3.times { execute(Giraffe::Run.load(run.path), runner, feedback: feedback, review_app: review_app) }
    assert_equal 2, review_app.asked, "a rerun finds the recorded result"
  end

  def test_a_deployment_recorded_before_the_result_is_stored_is_not_asked_for_again
    @github, feedback, review_app = PostGitHub.new, CleanFeedback.new, KeyedReviewApp.new
    review_app.die_after_creating = false
    run, runner = ui_delivery_runner(post_publication_script, review_app, feedback)
    crash_as_artifact_is_put(run, "browser_review")
    assert_raises(Crash) { execute(run, runner, feedback: feedback, review_app: review_app) }
    execute(Giraffe::Run.load(run.path), runner, feedback: feedback, review_app: review_app)
    assert_equal 1, review_app.asked
    assert_equal 1, review_app.created.length
  end

  def test_review_app_deploy_and_scenario_failures_return_to_build
    sources = {"deploy" => "warn 'deploy denied'; exit 3",
               "checkout" => "puts JSON.generate(scenarios: [{name: 'checkout', status: 'failed', reason: 'button hidden'}])"}
    sources.each do |failure, source|
      @github, feedback = PostGitHub.new, CleanFeedback.new
      command = [RbConfig.ruby, "-rjson", "-e", source]
      run, runner = ui_delivery_runner(post_publication_script, nil, feedback, review_app_command: command)
      assert_raises(Giraffe::Error) { execute(run, runner, feedback: feedback) }
      report = kept_artifact(run, "browser_review")
      assert_equal "failed", report["status"]
      assert_includes report["reason"], failure
      edge = run.events.find { |event| event["e"] == "edge" && event["from"] == "REVIEW-APP" }
      assert_equal "BUILD", edge["to"]
      assert_includes edge["reason"], report["reason"]
    end
  end

  def seed_runner
    @github, feedback = PostGitHub.new, CleanFeedback.new
    data = post_publication_script
    bytes = "# approved seed\r\nputs 'seeded'\n"
    data["build"][0]["writes"]["seed.rb"] = bytes
    log = File.join(@tmp, "seeding.jsonl")
    ENV["LINEAR_API_KEY"] = "controller-environment-sentinel"
    command = [RbConfig.ruby, "-rjson", "-e", <<~RUBY, log]
      abort "controller environment was inherited" if ENV.key?("LINEAR_API_KEY")
      if ENV.fetch("GIRAFFE_ACTION") == "deploy"
        File.binwrite("seed.rb", "# changed after approval\n")
        puts JSON.generate(url: "https://review.example.test", scenarios: [{name: "checkout", status: "passed"}])
      else
        copy = ENV.fetch("GIRAFFE_SEED_FILE")
        record = {path: copy, bytes: File.binread(copy), digest: ENV.fetch("GIRAFFE_SEED_SHA256"), key: ENV.fetch("GIRAFFE_IDEMPOTENCY_KEY")}
        File.open(ARGV.fetch(0), "a") { |file| file.puts(JSON.generate(record)) }
        File.binwrite("seed.rb", record.fetch(:bytes))
      end
    RUBY
    run, runner = ui_delivery_runner(data, nil, feedback, review_app_command: command, review_app_seed: "seed.rb")
    execute(run, runner, feedback: feedback)
    [run, runner, feedback, bytes, log]
  end

  def test_review_app_seed_requires_exact_sha256_approval_and_replays_without_seeding_again
    run, runner, feedback, bytes, log = seed_runner
    assert_equal 1, run.state.fetch("questions").length
    question = run.state.fetch("questions").fetch(0)
    digest = Digest::SHA256.hexdigest(bytes)
    assert_includes question.fetch("text"), digest
    assert_includes question.fetch("text"), bytes
    assert_includes question.fetch("id"), digest
    refute File.exist?(log)
    run.answer(question.fetch("id"), text: "yes")
    crash_as_artifact_is_put(run, "browser_review")
    assert_raises(Crash) { execute(run, runner, feedback: feedback) }
    assert_equal 1, File.readlines(log).length
    record = JSON.parse(File.readlines(log).fetch(0))
    assert_equal bytes, record.fetch("bytes")
    assert_equal digest, record.fetch("digest")
    assert_equal File.join(run.directory, "seed-#{digest}"), record.fetch("path")
    assert_includes record.fetch("key"), digest
    resumed = Giraffe::Run.load(run.path)
    execute(resumed, runner, feedback: feedback)
    assert_equal "delivered", resumed.state["status"]
    assert_equal 1, File.readlines(log).length
    assert_equal digest, kept_artifact(resumed, "browser_review").dig("seed_manifest", "script_sha256")
  end

  def test_review_app_seed_refusal_prevents_deployment_and_seeding
    run, runner, feedback, bytes, log = seed_runner
    run.answer(run.state.fetch("questions").fetch(0).fetch("id"), text: "no")
    error = assert_raises(Giraffe::Error) { execute(run, runner, feedback: feedback) }
    assert_includes error.message, "was not approved"
    assert_equal bytes, File.binread(File.join(run.directory, "worktree", "seed.rb"))
    refute File.exist?(log)
    refute run.state.fetch("runtime").fetch("effects", {}).values.any? { |effect| %w[deploy seed].include?(effect["effect"]) }
  end

  def test_replay_checks_github_even_after_the_publish_result_was_written
    @github = RecoveryGitHub.new
    run = start
    # The result is durable, but the publish and node-done events have not been appended.
    run.store.event_log.define_singleton_method(:emit_many) do |path, payloads:, **options|
      raise Crash if payloads.any? { |row| row["e"] == "publish" }
      super(path, payloads: payloads, **options)
    end
    assert_raises(Crash) { execute(run) }
    partial = run.coordinator.check(offline: true).dig("recovery", "partial_results")
    assert_equal ["PUBLISH"], partial.map { |row| row["node"] }
    # A successful retry must not need even a working push destination.
    @git.call(@repo, "remote", "set-url", "--push", "origin", File.join(@tmp, "unavailable.git"))
    changes = [{"state" => "closed"}, {"base_ref" => "other"}, Giraffe::Error.new("GitHub offline")]
    changes.each do |change|
      @github.now = change
      assert_raises(Giraffe::Error) { execute(Giraffe::Run.load(run.path)) }
      assert_unpublished(run)
    end
    @github.now = {}
    repositories = [{"id" => "other"}, {"name_with_owner" => "elsewhere/app"}]
    repositories.each do |change|
      @github.repository_now = change
      assert_raises(Giraffe::Error) { execute(Giraffe::Run.load(run.path)) }
      assert_unpublished(run)
    end
    @github.repository_now = {}
    @github.now = {"updated_at" => "2026-11-01T00:00:00Z"}
    resumed = Giraffe::Run.load(run.path)
    execute(resumed)
    assert_equal "draft_pr", resumed.state["status"]
    assert_equal [12], resumed.events.select { |row| row["e"] == "publish" }.map { |row| row["pr"] }
    assert_equal [["example/app", 12]] * (changes.size + repositories.size + 1), @github.asked
    assert_equal 1, @github.calls.length
    assert_empty @runner.calls
  end

  def assert_unpublished(run)
    observed = cli("observe", run.id, "--runs-dir", run.config["runs_dir"]).fetch("run")
    assert_equal "paused", observed["status"]
    assert_nil observed["publication"]
    refute observed["events"].any? { |row| row["e"] == "publish" }
    refute_equal "completed", observed["nodes"].find { |node| node["id"] == "PUBLISH" }["status"]
  end

  def test_feedback_to_build_leaves_out_the_raw_mutation_proofs
    data = bug_script
    # A surviving mutation sends VERIFY red after the spec audit ran, which an unmet acceptance clause no longer does.
    pinning = data["build"][0]["writes"]["test/greeting_test.rb"]
    data["build"][0]["writes"]["test/other_test.rb"] = "exit 0\n"
    with_fix_rounds(data, 1, "test/other_test.rb" => pinning)
    both = copy(data["spec_audit"][0])
    both["specs"] << both["specs"][0].merge("ref" => "test/other_test.rb:1")
    data["spec_audit"] = [both, both]
    run = start_bug
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    feedback = run.state.dig("runtime", "verification_feedback")
    refute feedback.key?("mutation_proofs")
    assert feedback.key?("spec_audit"), "BUILD still hears what the audit concluded"
  end

  def test_outputs_of_finished_attempts_do_not_accumulate_in_state
    big = "finding " * 25_000
    data = script
    data["triage"][0]["summary"] = big
    data["investigate"].each { |output| output["summary"] = big }
    data["review"][0]["summary"] = big
    data["audit"][0]["clauses"][0]["evidence"][0]["note"] = big
    run = start
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    assert_operator JSON.generate(run.state).bytesize, :<, 500_000
  end

  class Crash < Exception; end

  # A process that dies the moment the coordinator has recorded an artifact of the family. Whatever a step puts ends
  # there, so this holds whether it reaches the coordinator through a mixin of the harness or through a step object.
  def crash_after_putting(run, family)
    run.coordinator.define_singleton_method(:put_artifact) do |metadata, *rest, **options|
      super(metadata, *rest, **options).tap { raise Crash if metadata["family"] == family }
    end
  end

  def test_crash_between_builds_two_saves_preserves_the_review_history_after_a_fix
    %w[self_review build_manifest].each do |family|
      data = script
      data["review"].unshift({"questions" => [], "summary" => "Needs a fix", "findings" => [
        {"id" => "greeting", "severity" => "blocking", "file" => "app.rb", "reason" => "Adjust the greeting"}
      ]})
      data["build"] << {"output" => {"questions" => [], "summary" => "Addressed review"}, "writes" => {"app.rb" => "puts 'fixed again'\n"}}
      runner = Giraffe::Runners::Scripted.new(data)
      run = start(checks: [[RbConfig.ruby, "-e", "puts Process.clock_gettime(Process::CLOCK_MONOTONIC); #{'abort "wrong" unless File.read("app.rb").include?("fixed")'}"]])
      crash_after_putting(run, family)
      assert_raises(Crash) { execute(run, runner) }
      saved = run.coordinator.snapshot["artifacts"].find { |row| row["family"] == "self_review" }
      review_path = File.join(run.directory, saved.fetch("content_ref"))
      review = File.read(review_path)
      assert_equal 2, JSON.parse(review).fetch("reviews").length

      resumed = Giraffe::Run.load(run.path)
      execute(resumed, runner)
      assert_equal "draft_pr", resumed.state["status"], "after a crash following #{family}"
      assert_equal review, File.read(review_path)
      assert_equal 2, runner.calls.count { |call| call[:step] == "review" }, "the saved review needs no further model call"
    end
  end

  def build_worktree(run) = File.join(run.directory, "worktree")
  def build_attempt(run) = run.coordinator.snapshot["attempts"].find { |_id, row| row["node"] == "BUILD" }.first
  def build_record(run, family) = run.coordinator.snapshot["artifacts"].find { |row| row["family"] == family && row["status"] == "current" }
  def build_content_path(run, family) = File.join(run.directory, build_record(run, family)["content_ref"])
  def build_content(run, family) = JSON.parse(File.read(build_content_path(run, family)))

  # What the model was told: the last line of a prompt is the JSON of everything that is not instructions.
  def build_inputs(call) = JSON.parse(call[:prompt].lines.last).fetch("inputs")

  def test_build_commits_each_unit_in_plan_order_with_a_subject_from_its_summary_the_ticket_in_the_body_its_trailer_and_its_autocorrection
    data = script
    units = data["plan"][0]["implementation_plan"]["steps"]
    units.push(units[0].merge("id" => "second"), units[0].merge("id" => "third"))
    data["build"].push({"output" => {"questions" => [], "summary" => "Nothing for this unit"}}, edit("Add the third unit", "puts 'fixed'\nputs 'third'\n"))
    autocorrect = [RbConfig.ruby, "-e", "text = File.read('app.rb'); File.write('app.rb', text + \"# autocorrected\\n\") unless text.include?('autocorrected')"]
    run = start(lint: [autocorrect])
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    tree, attempt = build_worktree(run), build_attempt(run)
    commits = @git.call(tree, "log", "--reverse", "--format=%H", "#{run.state.dig('runtime', 'base_sha')}..HEAD").lines.map(&:strip)
    assert_equal 2, commits.length, "a unit with nothing to change makes no commit"
    note = "Ticket: #{ticket['id']} - #{ticket['title']}"
    assert_equal ["Update greeting\n\n#{note}\n\nGiraffe-Unit: build:#{attempt}:greeting", "Add the third unit\n\n#{note}\n\nGiraffe-Unit: build:#{attempt}:third"],
                 commits.map { |sha| @git.call(tree, "log", "-1", "--format=%B", sha).strip }
    assert_equal({"build:#{attempt}:greeting" => commits[0], "build:#{attempt}:second" => commits[0], "build:#{attempt}:third" => commits[1]},
                 run.state.dig("runtime", "build_commits"))
    assert_equal "puts 'fixed'\n# autocorrected", @git.call(tree, "show", "#{commits[0]}:app.rb"), "what autocorrect changed is in the commit"
    writes = calls_to("build").map { |call| build_inputs(call) }
    assert_equal %w[greeting second third], writes.map { |inputs| inputs.dig("assignment", "id") }
    assert_equal %w[ticket assignment test_plan reproduction], writes.first.keys
    assert_equal build_content(run, "test_plan"), writes.first["test_plan"]
    assert_nil writes.first["reproduction"]
  end

  def build_subjects(run)
    @git.call(build_worktree(run), "log", "--reverse", "--format=%s", "#{run.state.dig('runtime', 'base_sha')}..HEAD").lines.map(&:strip)
  end

  def blocking_finding = {"id" => "greeting", "severity" => "blocking", "file" => "app.rb", "reason" => "Adjust the greeting"}

  # A plan unit, a review fix and a verification fix, each reporting what it did.
  def three_round_script(plan:, review_fix:, verification_fix:)
    data = script
    data["build"] = [edit(plan, "puts 'wrong'\n"), edit(review_fix, "puts 'fixed'\n"), edit(verification_fix, "puts 'fixed'\n# adjusted\n")]
    none = {"questions" => [], "summary" => "Nothing left", "findings" => []}
    data["review"] = [{"questions" => [], "summary" => "Needs a fix", "findings" => [blocking_finding]}, none, none]
    unmet = copy(data["audit"][0])
    unmet["clauses"][0] = {"clause_id" => clauses[0], "verdict" => "unmet", "reason" => "Greeting needs another adjustment"}
    data["audit"] = [unmet, data["audit"][0]]
    data
  end

  def test_build_commit_subjects_of_a_multi_round_run_differ_and_each_reflects_its_summary
    summaries = ["Move sandbox skip into setup", "Move restore flag check into Run.restore", "Make the greeting say fixed"]
    run = start
    execute(run, three_round_script(plan: summaries[0], review_fix: summaries[1], verification_fix: summaries[2]))
    assert_equal "draft_pr", run.state["status"]
    subjects = build_subjects(run)
    assert_equal summaries, subjects
    assert_equal subjects.uniq, subjects
    assert subjects.none? { |subject| subject == ticket["title"] }, subjects.inspect
    assert subjects.all? { |subject| subject.length <= 72 }, subjects.inspect
    tree = build_worktree(run)
    first, second = run.coordinator.snapshot["attempts"].select { |_id, row| row["node"] == "BUILD" }.keys
    bodies = @git.call(tree, "log", "--reverse", "--format=%B%x00", "#{run.state.dig('runtime', 'base_sha')}..HEAD").split("\0").map(&:strip)
    keys = ["build:#{first}:greeting", "build:#{first}:fix-0", "build:#{second}:verification-fix"]
    bodies.zip(summaries, keys).each do |body, summary, key|
      assert_equal "#{summary}\n\nTicket: #{ticket['id']} - #{ticket['title']}\n\nGiraffe-Unit: #{key}", body
    end
  end

  def test_build_commit_subject_is_cut_at_a_word_boundary_within_the_limit
    long = "Move the sandbox skip into setup so that every restore path sees the same flag before it runs"
    data = script
    data["build"][0]["output"]["summary"] = long
    run = start
    execute(run, data)
    subject = build_subjects(run).first
    assert_operator subject.length, :<=, 72
    assert_operator subject.length, :>, 40
    assert long.start_with?(subject), subject
    assert_equal " ", long[subject.length], "cut between words"
  end

  def test_build_commit_subjects_fall_back_to_what_each_round_was_for_when_the_summary_is_blank
    run = start
    execute(run, three_round_script(plan: "  \n ", review_fix: " ", verification_fix: "\t"))
    assert_equal "draft_pr", run.state["status"]
    assert_equal ["Change greeting and preserve input behavior", "Fix review findings (round 1)", "Fix verification failures"], build_subjects(run)
  end

  def test_build_commit_subject_puts_a_past_tense_summary_in_the_imperative
    batch = Giraffe::Steps::Build::Batch.allocate
    {"Added a check" => "Add a check", "Moved the flag" => "Move the flag", "Updated greeting" => "Update greeting",
     "Fixed the bug" => "Fix the bug", "Changed it" => "Change it", "Dropped rows" => "Drop rows", "Made it so" => "Make it so",
     "Renamed x" => "Rename x", "Embed the flag" => "Embed the flag", "Speed up boot" => "Speed up boot", "Cached rows" => "Cached rows",
     "Proceed with it" => "Proceed with it", "Reused code" => "Reused code", "Add a check" => "Add a check"}.each do |given, wanted|
      assert_equal wanted, batch.send(:imperative, given)
    end
  end

  def test_build_commit_subjects_stay_distinct_when_two_rounds_report_the_same_summary
    data = script
    data["build"] = [edit("Make it say fixed", "puts 'wrong'\n"), edit("Make it say fixed", "puts 'fixed'\n")]
    data["review"].unshift({"questions" => [], "summary" => "Needs a fix", "findings" => [blocking_finding]})
    run = start
    execute(run, data)
    subjects = build_subjects(run)
    assert_equal 2, subjects.length
    assert_equal subjects.uniq, subjects
    assert subjects.all? { |subject| subject.start_with?("Make it say fixed") && subject.length <= 72 }, subjects.inspect
  end

  def test_build_commit_subjects_handle_long_plan_step_ids_when_summaries_repeat
    long_id = "preserve-session-cookies-when-restoring-expired-mobile-authentication-state"
    data = script
    units = data["plan"][0]["implementation_plan"]["steps"]
    units.push(units[0].merge("id" => long_id))
    data["build"] = [edit("Update session restoration", "puts 'fixed'\n"), edit("Update session restoration", "puts 'fixed'\n# step 2\n")]
    run = start
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    subjects = build_subjects(run)
    assert_equal 2, subjects.length
    assert_equal subjects.uniq, subjects
    assert subjects.all? { |subject| subject.start_with?("Update session restoration") && subject.length <= 72 }, subjects.inspect
    tree = build_worktree(run)
    assert_equal "", @git.call(tree, "status", "--porcelain")
    body = @git.call(tree, "log", "-1", "--format=%B")
    assert_includes body, "Giraffe-Unit: build:#{build_attempt(run)}:#{long_id}"
  end

  def test_repeated_verification_fixes_with_the_same_summary_get_distinct_subjects
    data = script
    data["build"] = [
      edit("Initial greeting change", "puts 'fixed'\n"),
      edit("Fix validation", "puts 'fixed'\n# fix 1\n"),
      edit("Fix validation", "puts 'fixed'\n# fix 2\n"),
      edit("Fix validation", "puts 'fixed'\n# fix 3\n")
    ]
    data["review"] = Array.new(4) { {"questions" => [], "summary" => "No blocking findings", "findings" => []} }
    unmet = ->(failed_indices, reason) do
      audit = copy(data["audit"][0])
      failed_indices.each { |index| audit["clauses"][index] = {"clause_id" => clauses[index], "verdict" => "unmet", "reason" => reason} }
      audit
    end
    data["audit"] = [
      unmet[[0], "First validation gap"],
      unmet[[1], "Second validation gap"],
      unmet[[0, 1], "Third validation gap"],
      data["audit"][0]
    ]
    run = start
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    subjects = build_subjects(run)
    assert_equal 4, subjects.length
    assert_equal subjects.uniq, subjects
    assert_equal ["Fix validation", "Fix validation (verification-fix)", "Fix validation (verification-fix #2)"], subjects[1..3]
    assert subjects.all? { |subject| subject.length <= 72 }, subjects.inspect
  end

  def test_build_tells_the_writer_the_reproduction_it_is_to_fix
    data = bug_script
    run = start_bug
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    refute_nil run.state.dig("runtime", "reproduction")
    assert_equal run.state.dig("runtime", "reproduction"), build_inputs(calls_to("build").first)["reproduction"]
  end

  # Each round has its own reason to fix: first the checks fail and the review has only a nit to say, then the checks
  # pass and the review blocks, and then neither does.
  def test_build_has_what_its_checks_and_its_review_block_fixed_and_saves_every_review_it_took
    data = script
    data["build"][0]["writes"] = {"app.rb" => "puts 'wrong'\n"}
    data["build"] << edit("Made it say fixed", "puts 'fixed'\n") << edit("Addressed the review", "puts 'fixed again'\n")
    blocking = {"id" => "greeting", "severity" => "blocking", "file" => "app.rb", "reason" => "Adjust the greeting"}
    nit = {"id" => "style", "severity" => "nit", "file" => "app.rb", "reason" => "Prefer double quotes"}
    data["review"] = [{"questions" => [], "summary" => "Only a nit", "findings" => [nit]}, {"questions" => [], "summary" => "Needs a fix", "findings" => [nit, blocking]},
                      {"questions" => [], "summary" => "Only a nit left", "findings" => [nit]}]
    run = start
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    reviews = calls_to("review").map { |call| build_inputs(call) }
    assert_equal %w[ticket plan diff checks], reviews.first.keys
    assert_equal build_content(run, "implementation_plan"), reviews.first["plan"]
    assert_equal [[1], [0], [0]], reviews.map { |inputs| inputs["checks"].map { |check| check["exit_code"] } }
    assert_includes reviews[0]["diff"], "+puts 'wrong'"
    assert_includes reviews[2]["diff"], "+puts 'fixed again'"
    fixes = calls_to("build").drop(1).map { |call| build_inputs(call) }
    assert_equal %w[ticket findings failed_checks test_plan reproduction], fixes.first.keys
    assert_equal [[], [blocking]], fixes.map { |inputs| inputs["findings"] }, "a nit does not hold a candidate back, and a finding does"
    assert_equal [reviews[0]["checks"], []], fixes.map { |inputs| inputs["failed_checks"] }, "a review with nothing to say does not excuse failing checks"
    candidate = @git.head(build_worktree(run))
    assert_equal JSON.generate("candidate_sha" => candidate, "reviews" => data["review"]), File.read(build_content_path(run, "self_review"))
    assert_equal JSON.generate("candidate_sha" => candidate, "base_sha" => run.state.dig("runtime", "base_sha"), "steps" => ["greeting"], "checks" => reviews.last["checks"]),
                 File.read(build_content_path(run, "build_manifest"))
    assert_equal ["independent_review", candidate, candidate, clauses], build_record(run, "self_review").values_at("perspective", "candidate_sha", "input_sha", "covered_outcomes")
    assert_equal ["author", candidate, candidate, clauses], build_record(run, "build_manifest").values_at("perspective", "candidate_sha", "input_sha", "covered_outcomes")
  end

  def test_build_review_and_repair_keep_early_failure_evidence_past_the_excerpt_limit
    check_script = <<~'RUBY'
      exit 0 if File.read("app.rb").include?("fixed")
      gh_secret = "ghp_" + ("a" * 36)
      lin_secret = "lin_api_" + ("b" * 32)
      puts "== tests/harness_test.sh"
      puts "  1) Failure:"
      puts "HarnessTest#test_commit_subject_numbers_review_fix [tests/harness_test.rb:2625]:"
      puts "Expected: \"Fix review 1 (token #{gh_secret})\""
      puts "  Actual: \"Fix review 0\""
      puts ""
      puts "120 runs, 400 assertions, 1 failures, 0 errors, 0 skips"
      puts "== tests/failure_queue_test.sh"
      puts "ok 1 - fails closed"
      puts "12 runs, 18 assertions, 0 failures, 0 errors, 0 skips"
      300.times { |i| puts "ok #{i + 1} - passing café line #{i + 1} " + ("." * 45) }
      puts "late secret #{lin_secret}"
      warn "FAILED: tests/harness_test.sh"
      exit 2
    RUBY

    check_path = File.join(@tmp, "check.rb")
    File.write(check_path, check_script)

    data = script
    data["build"][0]["writes"] = {"app.rb" => "puts 'wrong'\n"}
    data["build"] << edit("Make greeting say fixed", "puts 'fixed'\n")
    data["review"] = [{"questions" => [], "summary" => "Check failed", "findings" => []},
                      {"questions" => [], "summary" => "Checks pass", "findings" => []}]

    run = start(checks: [[RbConfig.ruby, check_path]])
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]

    review_call = calls_to("review").first
    repair_call = calls_to("build")[1]
    refute review_call[:writable]
    assert repair_call[:writable]
    refute repair_call.key?(:profile)

    [build_inputs(review_call).fetch("checks").first, build_inputs(repair_call).fetch("failed_checks").first].each do |check|
      excerpt = check.fetch("excerpt")
      assert_equal 2, check["exit_code"]
      assert_operator excerpt.bytesize, :<=, Giraffe::Checks::EXCERPT_LIMIT
      assert excerpt.valid_encoding?
      assert JSON.generate(check)
      assert_includes excerpt, "HarnessTest#test_commit_subject_numbers_review_fix"
      assert_includes excerpt, "tests/harness_test.rb:2625"
      assert_includes excerpt, "Expected:"
      assert_includes excerpt, "Actual:"
      assert_includes excerpt, "Fix review 0"
      assert_includes excerpt, "FAILED: tests/harness_test.sh"
      assert_includes excerpt, "[REDACTED]"
      refute_includes excerpt, "ghp_"
      refute_includes excerpt, "lin_api_"
      refute_includes excerpt, "a" * 36
      refute_includes excerpt, "b" * 32
    end

    refute_includes File.read(build_content_path(run, "build_manifest")), "ghp_"
    refute_includes File.read(build_content_path(run, "build_manifest")), "lin_api_"
  end

  def test_build_gives_up_when_its_fixes_run_out_of_rounds_and_a_fix_that_changed_nothing_is_not_reviewed
    data = script
    blocking = {"id" => "greeting", "severity" => "blocking", "file" => "app.rb", "reason" => "Adjust the greeting"}
    data["review"] = [{"questions" => [], "summary" => "Needs a fix", "findings" => [blocking]}]
    data["build"] += [{"output" => {"questions" => [], "summary" => "Nothing to change"}}] * 2
    run = start(max_fix_rounds: 2)
    error = assert_raises(Giraffe::Error) { execute(run, data) }
    assert_equal "BUILD reached its fix-round limit; the writer remains open for inspection", error.message
    assert_equal [error.message, "paused"], run.state.values_at("error", "status")
    assert_equal 1, calls_to("review").length, "a fix that changed nothing leaves nothing new to review"
    assert_equal 3, calls_to("build").length, "the unit, and then a fix for each round"
    assert_equal [[blocking]] * 2, calls_to("build").last(2).map { |call| build_inputs(call)["findings"] }
    assert_empty @github.calls
  end

  def limit_script(reviews, fixes: 3)
    data = script
    blocked = {"questions" => [], "summary" => "Needs a fix", "findings" => [blocking_finding]}
    clean = {"questions" => [], "summary" => "No blocking findings", "findings" => []}
    data["review"] = reviews.map { |verdict| verdict.is_a?(Exception) ? verdict : (verdict == :block ? blocked.dup : clean.dup) }
    data["build"] += Array.new(fixes) { |index| edit("Fix #{index}", "puts 'fixed' # fix #{index}\n") }
    data
  end

  def test_a_final_fix_that_passes_review_closes_build_without_the_limit_error
    run = start(max_fix_rounds: 2)
    execute(run, limit_script(%i[block block pass]))
    assert_equal "draft_pr", run.state["status"]
    assert_equal 3, calls_to("review").length, "the final fix is reviewed before BUILD decides"
    assert_equal 3, calls_to("build").length, "the unit and one fix for each round"
    assert_equal 3, build_content(run, "self_review")["reviews"].length
  end

  def test_a_run_paused_at_the_fix_round_limit_resumes_with_one_more_reviewed_fix_round
    limit = "BUILD reached its fix-round limit; the writer remains open for inspection"
    run = start(max_fix_rounds: 2)
    runner = Giraffe::Runners::Scripted.new(limit_script([:block] * 6))
    error = assert_raises(Giraffe::Error) { execute(run, runner) }
    assert_equal [limit, "paused"], [error.message, run.state["status"]]
    attempt = build_attempt(run)
    assert_build_progress(run, review: 3, fixes: 2)
    commits = -> { Giraffe::Run.load(run.path).state.dig("runtime", "build_commits") }
    before = commits.call
    assert_includes before.keys, "build:#{attempt}:fix-0"
    assert_includes before.keys, "build:#{attempt}:fix-1"
    builds, reviews = runner.calls.count { |call| call[:step] == "build" }, runner.calls.count { |call| call[:step] == "review" }

    resumed = Giraffe::Run.load(run.path)
    error = assert_raises(Giraffe::Error) { execute(resumed, runner) }
    assert_equal limit, error.message, "a still-blocking review stops at the limit again"
    after = commits.call
    assert_includes after.keys, "build:#{attempt}:fix-2"
    assert_equal before, after.slice(*before.keys), "earlier fix commits are unchanged"
    assert_equal builds + 1, runner.calls.count { |call| call[:step] == "build" }, "exactly one extra fix round ran"
    assert_equal reviews + 1, runner.calls.count { |call| call[:step] == "review" },
                 "the unchanged head reuses its final review and only the new fix commit is reviewed"
    assert_equal "review", runner.calls.last[:step], "the new fix commit was reviewed"
    assert_equal after["build:#{attempt}:fix-2"], @git.head(build_worktree(resumed))
    assert_build_progress(resumed, review: 4, fixes: 3)
  end

  def assert_build_progress(run, review:, fixes:)
    observed = read_run(run.config["runs_dir"], run.id)
    build = observed.fetch("nodes").find { |node| node["id"] == "BUILD" }
    assert_equal "paused", build["status"]
    assert_equal run.state["error"], build["reason"]
    assert_equal({"review" => review, "review_limit" => review, "fixes" => fixes}, build["build_round"])
    assert_equal({"reason" => "fix_round_limit", "worktree" => build_worktree(run)}, build["build_recovery"])
  end

  def test_partial_offset_crash_after_fix_0_resumes_within_remaining_fix_rounds
    limit = "BUILD reached its fix-round limit; the writer remains open for inspection"
    run = start(max_fix_rounds: 3)
    runner = Giraffe::Runners::Scripted.new(limit_script([:block, Crash.new, :block, :block, :block, :block], fixes: 4))
    assert_raises(Crash) { execute(run, runner) }
    attempt = build_attempt(run)
    commits = -> { Giraffe::Run.load(run.path).state.dig("runtime", "build_commits") }
    assert_includes commits.call.keys, "build:#{attempt}:fix-0"
    refute_includes commits.call.keys, "build:#{attempt}:fix-1"

    resumed = Giraffe::Run.load(run.path)
    error = assert_raises(Giraffe::Error) { execute(resumed, runner) }
    assert_equal limit, error.message
    after = commits.call.keys.select { |key| key.start_with?("build:#{attempt}:fix-") }
    assert_equal %W[build:#{attempt}:fix-0 build:#{attempt}:fix-1 build:#{attempt}:fix-2], after
    assert_equal 4, runner.calls.count { |call| call[:step] == "build" }, "the unit plus the remaining fix rounds up to max_fix_rounds"
  end

  def test_partial_offset_crash_inside_fix_round_reuses_cached_review_on_resume
    data = limit_script(%i[block block pass])
    data["build"].insert(2, Crash.new)
    run = start(max_fix_rounds: 3)
    runner = Giraffe::Runners::Scripted.new(data)
    assert_raises(Crash) { execute(run, runner) }
    attempt = build_attempt(run)
    reviews_before = runner.calls.count { |call| call[:step] == "review" }
    assert_equal 2, reviews_before

    resumed = Giraffe::Run.load(run.path)
    execute(resumed, runner)
    assert_equal "draft_pr", resumed.state["status"]
    assert_includes Giraffe::Run.load(run.path).state.dig("runtime", "build_commits").keys, "build:#{attempt}:fix-1"
    assert_equal reviews_before + 1, runner.calls.count { |call| call[:step] == "review" },
                 "resuming past fix-0 offsets the review unit and reuses the kept review-1 from the ledger"
  end

  def test_plan_step_named_fix_greeting_or_fix_number_does_not_shrink_fix_rounds
    %w[fix-greeting fix-1].each do |step_id|
      data = limit_script(%i[block block block pass], fixes: 3)
      data["plan"][0]["implementation_plan"]["steps"][0]["id"] = step_id
      run = start(max_fix_rounds: 3)
      runner = Giraffe::Runners::Scripted.new(data)
      execute(run, runner)
      assert_equal "draft_pr", run.state["status"], "plan step #{step_id} still gets all 3 review fix rounds"
      assert_equal 4, runner.calls.count { |call| call[:step] == "build" }, "plan step #{step_id} plus 3 fixes"
      assert_equal 4, runner.calls.count { |call| call[:step] == "review" }
      attempt = build_attempt(run)
      commits = Giraffe::Run.load(run.path).state.dig("runtime", "build_commits")
      assert_includes commits.keys, "build:#{attempt}:#{step_id}"
      expected_fixes = step_id == "fix-1" ? %w[fix-2 fix-3 fix-4] : %w[fix-0 fix-1 fix-2]
      expected_fixes.each { |unit| assert_includes commits.keys, "build:#{attempt}:#{unit}" }
    end
  end

  def test_resumed_fix_round_that_passes_keeps_full_review_history_in_self_review
    limit = "BUILD reached its fix-round limit; the writer remains open for inspection"
    data = limit_script(%i[block block block pass], fixes: 3)
    summaries = ["Blocking 0", "Blocking 1", "Blocking 2", "Final pass"]
    data["review"].zip(summaries).each { |review, summary| review["summary"] = summary }
    run = start(max_fix_rounds: 2)
    runner = Giraffe::Runners::Scripted.new(data)
    error = assert_raises(Giraffe::Error) { execute(run, runner) }
    assert_equal [limit, "paused"], [error.message, run.state["status"]]

    resumed = Giraffe::Run.load(run.path)
    execute(resumed, runner)
    assert_equal "draft_pr", resumed.state["status"]
    assert_equal summaries, build_content(resumed, "self_review")["reviews"].map { |review| review["summary"] }
    assert_equal 4, runner.calls.count { |call| call[:step] == "review" }
  end

  def test_prefixed_plan_steps_do_not_block_resumed_fix_rounds
    limit = "BUILD reached its fix-round limit; the writer remains open for inspection"
    data = limit_script(%i[block block block block pass], fixes: 4)
    step = data["plan"][0]["implementation_plan"]["steps"][0]
    data["plan"][0]["implementation_plan"]["steps"] = [step.merge("id" => "fix-3-docs"), step.merge("id" => "fix-3-tests")]
    data["build"].insert(1, edit("Add second plan step", "puts 'fixed' # second plan step\n"))
    run = start(max_fix_rounds: 3)
    runner = Giraffe::Runners::Scripted.new(data)
    error = assert_raises(Giraffe::Error) { execute(run, runner) }
    assert_equal [limit, "paused"], [error.message, run.state["status"]]

    resumed = Giraffe::Run.load(run.path)
    execute(resumed, runner)
    assert_equal "draft_pr", resumed.state["status"]
    attempt = build_attempt(resumed)
    commits = Giraffe::Run.load(run.path).state.dig("runtime", "build_commits")
    %w[fix-3-docs fix-3-tests fix-4 fix-5 fix-6 fix-7].each { |unit| assert_includes commits.keys, "build:#{attempt}:#{unit}" }
    assert_equal 5, build_content(resumed, "self_review")["reviews"].length
  end

  def test_build_that_changed_nothing_from_the_base_cannot_pass_review
    data = script
    data["build"][0].delete("writes")
    run = start(checks: [[RbConfig.ruby, "-e", "exit 0"]])
    error = assert_raises(Giraffe::Error) { execute(run, data) }
    assert_equal "BUILD produced no change from the base", error.message
    assert_equal 1, calls_to("review").length
    assert_empty @github.calls
  end

  def test_build_refuses_checks_that_change_what_they_were_asked_about
    tampering = Object.new
    tampering.define_singleton_method(:run) do |cwd, commands:, **_|
      return [] if commands == []
      File.write(File.join(cwd, "app.rb"), "puts 'tampered'\n")
      [{"command" => ["check"], "exit_code" => 0, "excerpt" => "ok"}]
    end
    run = start
    error = assert_raises(Giraffe::Error) { execute(run, script, checks: tampering) }
    assert_match(/read-only step/, error.message)
    assert_empty calls_to("review"), "a candidate the checks changed is not reviewed"
  end

  # A BUILD that was killed after it saved its review and before it put its manifest. Its checks pass until a flag
  # file says otherwise: one makes them fail, and the other makes them rewrite a file they were only to run against.
  def build_crashed_after_its_review
    failing, rewriting = %w[checks-fail checks-rewrite].map { |name| File.join(@tmp, name) }
    check = "exit 1 if File.exist?(#{failing.inspect}); File.write('app.rb', \"puts 'fixed'\\n# rewritten\\n\") if File.exist?(#{rewriting.inspect}); " \
            "abort 'wrong' unless File.read('app.rb').include?('fixed')"
    run = start(checks: [[RbConfig.ruby, "-e", check]])
    crash_after_putting(run, "self_review")
    runner = Giraffe::Runners::Scripted.new(script)
    assert_raises(Crash) { execute(run, runner) }
    [Giraffe::Run.load(run.path), runner, failing, rewriting]
  end

  # A BUILD whose first writer call edits a tracked file, adds an untracked one, and then stops as `how` says.
  def build_paused_with_edits(how, mode: nil, edit: true)
    stopping = lambda do |request|
      if edit
        File.write(File.join(request[:cwd], "app.rb"), "puts 'partial'\n")
        File.write(File.join(request[:cwd], "notes.txt"), "half done\n")
      end
      raise Giraffe::MaxTurns, "error_max_turns" if how == :max_turns
      {"output" => {"questions" => ["Which greeting exactly?"]}}
    end
    data = script.merge("build" => [stopping, script["build"].first])
    run = start
    run.checkpoint("build_recovery", value: {"mode" => mode}) if mode
    runner = Giraffe::Runners::Scripted.new(data)
    if how == :max_turns
      assert_raises(Giraffe::MaxTurns) { execute(run, runner) }
    else
      execute(run, runner)
      run.answer(run.state["questions"].first["id"], text: "Use fixed")
    end
    [Giraffe::Run.load(run.path), runner]
  end

  def test_questions_after_edits_resume_keeping_them_and_tell_the_writer
    resumed, runner = build_paused_with_edits(:questions)
    tree = build_worktree(resumed)
    entry = resumed.state.dig("runtime", "interruptions").values.first
    assert_equal ["open", "questions", ["app.rb"], ["notes.txt"]], entry.values_at("status", "reason", "modified", "untracked")
    execute(resumed, runner)
    assert_equal "draft_pr", resumed.state["status"]
    writer = runner.calls.select { |call| call[:step] == "build" }.last
    assert_includes writer[:prompt], "interrupted_edits"
    assert_includes writer[:prompt], "notes.txt"
    assert_equal "resolved", resumed.state.dig("runtime", "interruptions").values.first["status"]
    assert_equal "kept", resumed.state.dig("runtime", "interruptions").values.first["action"]
    assert_equal "", @git.call(tree, "status", "--porcelain")
  end

  def test_max_turns_after_edits_resume_proceeds
    resumed, runner = build_paused_with_edits(:max_turns)
    assert_equal "max_turns", resumed.state.dig("runtime", "interruptions").values.first["reason"]
    execute(resumed, runner)
    assert_equal "draft_pr", resumed.state["status"]
  end

  def test_discard_resets_tracked_changes_removes_untracked_files_and_records_it
    resumed, runner = build_paused_with_edits(:questions, mode: "discard")
    tree = build_worktree(resumed)
    execute(resumed, runner)
    assert_equal "draft_pr", resumed.state["status"]
    entry = resumed.state.dig("runtime", "interruptions").values.first
    assert_equal ["resolved", "discarded"], entry.values_at("status", "action")
    refute File.exist?(File.join(tree, "notes.txt"))
    refute_includes runner.calls.select { |call| call[:step] == "build" }.last[:prompt], "interrupted_edits"
  end

  def test_a_dirty_tree_with_a_different_head_than_the_interruption_is_refused
    resumed, runner = build_paused_with_edits(:questions)
    tree = build_worktree(resumed)
    key = resumed.state.dig("runtime", "interruptions").keys.first
    resumed.checkpoint_entry("interruptions", key: key, value: resumed.state.dig("runtime", "interruptions", key).merge("head" => "0" * 40))
    error = assert_raises(Giraffe::Error) { execute(Giraffe::Run.load(resumed.path), runner) }
    assert_equal "worktree is dirty; inspect or restore interrupted work before resuming: #{tree}", error.message
  end

  def recover(run, **options) = Giraffe::ResumeRecovery.new(run, options: options).call
  def dirty_refusal(tree) = "worktree is dirty; inspect or restore interrupted work before resuming: #{tree}"

  def test_extra_turns_after_max_turns_grant_a_larger_limit_under_a_new_call_key_without_touching_earlier_calls
    resumed, runner = build_paused_with_edits(:max_turns)
    before = JSON.parse(JSON.generate(resumed.state.dig("runtime", "calls")))
    pinned = Integer(resumed.config["max_turns"])
    recover(resumed, extra_turns: 5)
    execute(resumed, runner)
    assert_equal "draft_pr", resumed.state["status"]
    writers = runner.calls.select { |call| call[:step] == "build" }
    refute writers.first.key?(:max_turns), "the first call ran on the pinned limit"
    assert_equal pinned + 5, writers.last[:max_turns]
    assert_equal pinned, Integer(resumed.config["max_turns"])
    after = resumed.state.dig("runtime", "calls")
    assert_operator after.length, :>, before.length
    before.each { |key, entry| assert_equal JSON.generate(entry), JSON.generate(after[key]), "call #{key} was changed" }
    grant = resumed.state.dig("runtime", "turn_grants").values.first
    assert_equal 5, grant["amount"]
  end

  def test_keeping_and_discarding_together_is_refused
    resumed, = build_paused_with_edits(:questions)
    error = assert_raises(Giraffe::Error) { recover(resumed, keep_edits: true, discard_edits: true) }
    assert_equal "--keep-edits and --discard-edits cannot be used together", error.message
    assert_equal "open", resumed.state.dig("runtime", "interruptions").values.first["status"]
  end

  def test_an_explicit_discard_resets_tracked_files_and_removes_untracked_ones_before_the_writer_runs
    resumed, runner = build_paused_with_edits(:questions)
    tree = build_worktree(resumed)
    seen = nil
    fixing = lambda do |request|
      seen = [File.read(File.join(request[:cwd], "app.rb")), File.exist?(File.join(request[:cwd], "notes.txt"))]
      File.write(File.join(request[:cwd], "app.rb"), "puts 'fixed'\n")
      {"questions" => [], "summary" => "Updated greeting"}
    end
    data = script.merge("build" => [fixing])
    recover(resumed, discard_edits: true)
    execute(resumed, data)
    assert_equal ["puts 'base'\n", false], seen
    entry = resumed.state.dig("runtime", "interruptions").values.first
    assert_equal ["resolved", "discarded"], entry.values_at("status", "action")
    assert_equal ["discard"], resumed.state.dig("runtime", "build_recovery", "history").map { |item| item["mode"] }
    assert_equal "", @git.call(tree, "status", "--porcelain")
    refute_includes runner.calls.select { |call| call[:step] == "build" }.last[:prompt], "interrupted_edits"
  end

  def test_a_dirty_tree_with_no_interruption_record_is_still_refused
    resumed, runner = build_paused_with_edits(:questions)
    tree = build_worktree(resumed)
    resumed.checkpoint("interruptions", value: {})
    error = assert_raises(Giraffe::Error) { execute(Giraffe::Run.load(resumed.path), runner) }
    assert_equal dirty_refusal(tree), error.message
    assert_equal "puts 'partial'\n", File.read(File.join(tree, "app.rb"))
  end

  def test_a_plain_error_after_edits_is_still_refused_on_resume_even_when_discard_is_asked
    run = start
    data = script
    data["build"] = [lambda { |request| File.write(File.join(request[:cwd], "notes.txt"), "x"); raise Giraffe::Error, "writer crashed" }]
    assert_raises(Giraffe::Error) { execute(run, data) }
    resumed = Giraffe::Run.load(run.path)
    assert_empty resumed.state.dig("runtime", "interruptions").to_h
    recover(resumed, discard_edits: true)
    error = assert_raises(Giraffe::Error) { execute(resumed) }
    assert_equal dirty_refusal(build_worktree(resumed)), error.message
    assert File.exist?(File.join(build_worktree(resumed), "notes.txt"))
  end

  def test_discarding_leaves_an_earlier_unit_s_committed_work_alone
    data = script
    units = data["plan"][0]["implementation_plan"]["steps"]
    units.push(units[0].merge("id" => "second"))
    parking = lambda do |request|
      File.write(File.join(request[:cwd], "app.rb"), "puts 'partial'\n")
      File.write(File.join(request[:cwd], "notes.txt"), "half done\n")
      {"output" => {"questions" => ["Which greeting exactly?"]}}
    end
    data["build"] = [{"output" => {"questions" => [], "summary" => "First unit"}, "writes" => {"earlier.txt" => "committed\n"}}, parking,
                     {"output" => {"questions" => [], "summary" => "Second unit"}, "writes" => {"app.rb" => "puts 'fixed'\n"}}]
    run = start
    execute(run, data)
    run.answer(run.state["questions"].first["id"], text: "Use fixed")
    resumed = Giraffe::Run.load(run.path)
    tree = build_worktree(resumed)
    committed = @git.head(tree)
    recover(resumed, discard_edits: true)
    execute(resumed, @runner)
    assert_equal "draft_pr", resumed.state["status"]
    assert_equal "committed\n", File.read(File.join(tree, "earlier.txt"))
    assert_includes @git.call(tree, "log", "--format=%H"), committed
    refute File.exist?(File.join(tree, "notes.txt"))
  end

  def test_invalid_extra_turns_are_rejected_without_recording_anything
    resumed, = build_paused_with_edits(:max_turns)
    room = Giraffe::ResumeRecovery::MAX_TURNS - Integer(resumed.config["max_turns"])
    [0, -3, 1.5, "4", room + 1].each do |amount|
      assert_raises(Giraffe::Error, "#{amount.inspect} should be refused") { recover(resumed, extra_turns: amount) }
    end
    assert_nil resumed.state.dig("runtime", "turn_grants")
    recover(resumed, extra_turns: room)
    assert_equal room, resumed.state.dig("runtime", "turn_grants").values.first["amount"]
  end

  # `giraffe resume` as the command line runs it: the controller wraps the harness and hands it the recovery as its ready callback.
  def resume_through_controller(run, runner, **options)
    harness, github = Giraffe::Harness, @github
    original = harness.method(:new)
    harness.define_singleton_method(:new) { |target, **kwargs| original.call(target, runner: runner, github: github, **kwargs) }
    Giraffe::Controller.new(options).change(run, command: "resume", args: [])
  ensure
    harness.singleton_class.send(:remove_method, :new)
  end

  def build_calls(runner) = runner.calls.select { |call| call[:step] == "build" }

  def test_a_plain_resume_through_the_controller_after_questions_with_edits_keeps_them
    resumed, runner = build_paused_with_edits(:questions)
    resume_through_controller(resumed, runner)
    assert_equal "draft_pr", resumed.state["status"]
    assert_includes build_calls(runner).last[:prompt], "interrupted_edits"
    assert_equal ["resolved", "kept"], resumed.state.dig("runtime", "interruptions").values.first.values_at("status", "action")
  end

  def test_extra_turns_through_the_controller_after_max_turns_with_a_clean_tree
    resumed, runner = build_paused_with_edits(:max_turns, edit: false)
    entry = resumed.state.dig("runtime", "interruptions").values.first
    assert_equal ["open", "max_turns", [], []], entry.values_at("status", "reason", "modified", "untracked")
    resume_through_controller(resumed, runner, extra_turns: 7)
    assert_equal "draft_pr", resumed.state["status"]
    assert_equal Integer(resumed.config["max_turns"]) + 7, build_calls(runner).last[:max_turns]
    grant = resumed.state.dig("runtime", "turn_grants").values.first
    assert_equal [7], grant["grants"].map { |item| item["amount"] }
    assert grant["grants"].first["resume"]
  end

  def test_extra_turns_through_the_controller_after_max_turns_with_edits_keep_them
    resumed, runner = build_paused_with_edits(:max_turns)
    resume_through_controller(resumed, runner, keep_edits: true, extra_turns: 5)
    assert_equal "draft_pr", resumed.state["status"]
    assert_includes build_calls(runner).last[:prompt], "notes.txt"
    assert_equal Integer(resumed.config["max_turns"]) + 5, build_calls(runner).last[:max_turns]
  end

  def test_discard_through_the_controller_removes_the_edits_and_records_the_resume
    resumed, runner = build_paused_with_edits(:max_turns)
    resume_through_controller(resumed, runner, discard_edits: true)
    assert_equal "draft_pr", resumed.state["status"]
    refute File.exist?(File.join(build_worktree(resumed), "notes.txt"))
    assert_equal ["resolved", "discarded"], resumed.state.dig("runtime", "interruptions").values.first.values_at("status", "action")
    assert_equal ["discard"], resumed.state.dig("runtime", "build_recovery", "history").map { |item| item["mode"] }
  end

  def test_a_plain_resume_after_an_earlier_discard_goes_back_to_keeping_edits
    resumed, runner = build_paused_with_edits(:questions)
    recover(resumed, discard_edits: true)
    assert_equal "discard", resumed.state.dig("runtime", "build_recovery", "mode")
    resume_through_controller(resumed, runner)
    assert_equal "draft_pr", resumed.state["status"]
    assert_includes build_calls(runner).last[:prompt], "interrupted_edits"
    assert_equal ["resolved", "kept"], resumed.state.dig("runtime", "interruptions").values.first.values_at("status", "action")
    assert_equal ["discard", "keep"], resumed.state.dig("runtime", "build_recovery", "history").map { |item| item["mode"] }
  end

  def test_the_controller_refuses_bad_recovery_requests_before_recording_anything
    resumed, = build_paused_with_edits(:questions)
    revision = resumed.state["revision"]
    [[{keep_edits: true, discard_edits: true}, "resume"], [{extra_turns: 5}, "resume"], [{extra_turns: 0}, "resume"],
     [{extra_turns: 500}, "resume"], [{discard_edits: true}, "cancel"]].each do |options, command|
      assert_raises(Giraffe::Error, options.inspect) { Giraffe::Controller.new(options).change(resumed, command: command, args: []) }
    end
    assert_equal revision, resumed.state["revision"]
    assert_nil resumed.state.dig("runtime", "build_recovery")
  end

  def test_extra_turns_need_a_unit_that_stopped_on_max_turns
    resumed, = build_paused_with_edits(:questions)
    error = assert_raises(Giraffe::Error) { recover(resumed, extra_turns: 5) }
    assert_equal "--extra-turns requires a unit paused on max_turns", error.message
  end

  def test_unexpected_manual_edits_outside_interruption_are_refused_on_keep_and_discard
    File.write(File.join(@repo, "other.rb"), "puts 'other'\n")
    @git.commit(@repo, message: "add other")
    @git.call(@repo, "push", "origin", "main")
    resumed, runner = build_paused_with_edits(:questions)
    tree = build_worktree(resumed)
    File.write(File.join(tree, "manual.txt"), "handwritten\n")
    File.write(File.join(tree, "other.rb"), "puts 'manual'\n")

    keep_error = assert_raises(Giraffe::Error) { execute(Giraffe::Run.load(resumed.path), runner) }
    assert_includes keep_error.message, dirty_refusal(tree)
    assert_includes keep_error.message, "manual.txt"
    assert_includes keep_error.message, "other.rb"
    assert_equal "handwritten\n", File.read(File.join(tree, "manual.txt"))
    assert_equal "puts 'manual'\n", File.read(File.join(tree, "other.rb"))
    assert_equal "open", Giraffe::Run.load(resumed.path).state.dig("runtime", "interruptions").values.first["status"]

    resumed = Giraffe::Run.load(resumed.path)
    recover(resumed, discard_edits: true)
    discard_error = assert_raises(Giraffe::Error) { execute(Giraffe::Run.load(resumed.path), runner) }
    assert_includes discard_error.message, dirty_refusal(tree)
    assert_includes discard_error.message, "manual.txt"
    assert_includes discard_error.message, "other.rb"
    assert_equal "handwritten\n", File.read(File.join(tree, "manual.txt"))
    assert_equal "puts 'manual'\n", File.read(File.join(tree, "other.rb"))
    assert_equal "puts 'partial'\n", File.read(File.join(tree, "app.rb"))
    assert File.exist?(File.join(tree, "notes.txt"))
    assert_equal "open", Giraffe::Run.load(resumed.path).state.dig("runtime", "interruptions").values.first["status"]

    File.delete(File.join(tree, "manual.txt"))
    @git.call(tree, "checkout", "--", "other.rb")
    execute(Giraffe::Run.load(resumed.path), runner)
    assert_equal "draft_pr", Giraffe::Run.load(resumed.path).state["status"]
    refute File.exist?(File.join(tree, "notes.txt"))
  end

  def test_clean_max_turns_pause_refuses_unexpected_manual_edits_on_resume
    resumed, runner = build_paused_with_edits(:max_turns, edit: false)
    tree = build_worktree(resumed)
    File.write(File.join(tree, "manual.txt"), "do not touch\n")

    keep_error = assert_raises(Giraffe::Error) { execute(Giraffe::Run.load(resumed.path), runner) }
    assert_includes keep_error.message, dirty_refusal(tree)
    assert_includes keep_error.message, "manual.txt"
    assert_equal "do not touch\n", File.read(File.join(tree, "manual.txt"))

    resumed = Giraffe::Run.load(resumed.path)
    recover(resumed, discard_edits: true)
    discard_error = assert_raises(Giraffe::Error) { execute(Giraffe::Run.load(resumed.path), runner) }
    assert_includes discard_error.message, dirty_refusal(tree)
    assert_includes discard_error.message, "manual.txt"
    assert_equal "do not touch\n", File.read(File.join(tree, "manual.txt"))
  end

  def test_discard_reverts_only_recorded_paths_including_staged_edits_without_touching_ignored_files
    File.write(File.join(@repo, ".gitignore"), "*.log\n")
    @git.commit(@repo, message: "ignore logs")
    @git.call(@repo, "push", "origin", "main")
    stopping = lambda do |request|
      File.write(File.join(request[:cwd], "app.rb"), "puts 'partial'\n")
      File.write(File.join(request[:cwd], "staged.txt"), "staged new file\n")
      @git.call(request[:cwd], "add", "app.rb", "staged.txt")
      FileUtils.mkdir_p(File.join(request[:cwd], "scratch"))
      File.write(File.join(request[:cwd], "scratch/notes.txt"), "half done\n")
      {"output" => {"questions" => ["Which greeting exactly?"]}}
    end
    data = script.merge("build" => [stopping, script["build"].first])
    run = start
    runner = Giraffe::Runners::Scripted.new(data)
    execute(run, runner)
    run.answer(run.state["questions"].first["id"], text: "Use fixed")
    resumed = Giraffe::Run.load(run.path)
    tree = build_worktree(resumed)
    File.write(File.join(tree, "local.log"), "keep ignored file\n")

    recover(resumed, discard_edits: true)
    execute(resumed, runner)
    assert_equal "draft_pr", resumed.state["status"]
    refute File.exist?(File.join(tree, "staged.txt"))
    refute File.exist?(File.join(tree, "scratch/notes.txt"))
    refute Dir.exist?(File.join(tree, "scratch"))
    assert_equal "keep ignored file\n", File.read(File.join(tree, "local.log"))
  end

  def test_discard_restores_staged_renames_without_running_checkout_hooks
    marker = File.join(@tmp, "post-checkout-ran")
    hook = File.join(@repo, ".git/hooks/post-checkout")
    File.write(hook, "#!/bin/sh\necho ran > #{marker}\n")
    File.chmod(0o755, hook)
    stopping = lambda do |request|
      @git.call(request[:cwd], "mv", "app.rb", "renamed.rb")
      {"output" => {"questions" => ["Keep the new name?"]}}
    end
    data = script.merge("build" => [stopping, script["build"].first])
    run = start
    runner = Giraffe::Runners::Scripted.new(data)
    execute(run, runner)
    FileUtils.rm_f(marker)
    run.answer(run.state["questions"].first["id"], text: "Revert it")
    resumed = Giraffe::Run.load(run.path)
    tree = build_worktree(resumed)
    entry = resumed.state.dig("runtime", "interruptions").values.first
    assert_equal %w[app.rb renamed.rb], entry["modified"].sort
    assert_empty entry["untracked"]

    recover(resumed, discard_edits: true)
    execute(resumed, runner)
    assert_equal "draft_pr", resumed.state["status"]
    refute File.exist?(marker), "discard must not run repository checkout hooks"
    refute File.exist?(File.join(tree, "renamed.rb"))
    assert_equal "puts 'fixed'\n", File.read(File.join(tree, "app.rb"))
    assert_equal "", @git.call(tree, "status", "--porcelain")
  end

  def test_kept_review_fix_resumes_the_writer_even_when_partial_edits_already_pass_checks
    stopping_fix = lambda do |request|
      File.write(File.join(request[:cwd], "app.rb"), "puts 'fixed'\n")
      {"output" => {"questions" => ["Should we also log the greeting?"]}}
    end
    finishing_fix = lambda do |request|
      File.write(File.join(request[:cwd], "app.rb"), "puts 'fixed'\n# confirmed\n")
      {"questions" => [], "summary" => "Finish greeting fix"}
    end
    data = script
    data["build"] = [edit("Initial draft", "puts 'wrong'\n"), stopping_fix, finishing_fix]
    data["review"] = Array.new(2) { {"questions" => [], "summary" => "No blocking findings", "findings" => []} }
    run = start
    runner = Giraffe::Runners::Scripted.new(data)
    execute(run, runner)
    assert_equal "waiting_for_answers", run.state["status"]
    run.answer(run.state["questions"].first["id"], text: "No extra log")

    resumed = Giraffe::Run.load(run.path)
    execute(resumed, runner)
    assert_equal "draft_pr", resumed.state["status"]
    writers = build_calls(runner)
    assert_equal 3, writers.length, "the interrupted review fix must return to the writer before Rounds re-checks"
    assert_includes writers.last[:prompt], "interrupted_edits"
    assert_includes writers.last[:prompt], "failed_checks"
    tree = build_worktree(resumed)
    assert_equal "", @git.call(tree, "status", "--porcelain")
    assert_equal "puts 'fixed'\n# confirmed\n", File.read(File.join(tree, "app.rb"))
    assert_equal ["resolved", "kept"], resumed.state.dig("runtime", "interruptions").values.first.values_at("status", "action")
  end

  def test_resumed_final_review_fix_reviews_once_and_stops_at_the_limit_when_still_blocking
    stopping_fix = lambda do |request|
      File.write(File.join(request[:cwd], "app.rb"), "puts 'partial'\n")
      {"output" => {"questions" => ["How should the greeting read?"]}}
    end
    finishing_fix = lambda do |request|
      File.write(File.join(request[:cwd], "app.rb"), "puts 'fixed'\n# fix 0\n")
      {"questions" => [], "summary" => "Fix greeting"}
    end
    data = script
    blocked = {"questions" => [], "summary" => "Needs a fix", "findings" => [blocking_finding]}
    data["build"] = [edit("Initial draft", "puts 'wrong'\n"), stopping_fix, finishing_fix]
    data["review"] = [blocked.dup, blocked.dup]
    run = start(max_fix_rounds: 1)
    runner = Giraffe::Runners::Scripted.new(data)
    execute(run, runner)
    assert_equal "waiting_for_answers", run.state["status"]
    run.answer(run.state["questions"].first["id"], text: "Use fixed")

    resumed = Giraffe::Run.load(run.path)
    error = assert_raises(Giraffe::Error) { execute(resumed, runner) }
    assert_equal "BUILD reached its fix-round limit; the writer remains open for inspection", error.message
    assert_equal 2, calls_to("review").length, "final fix is reviewed once per GIR-78"
    assert_equal 3, build_calls(runner).length, "no extra fix round runs after the final fix fails review"
    attempt = build_attempt(resumed)
    commits = Giraffe::Run.load(run.path).state.dig("runtime", "build_commits")
    assert_includes commits.keys, "build:#{attempt}:fix-0"
    refute_includes commits.keys, "build:#{attempt}:fix-1"
    tree = build_worktree(resumed)
    assert_equal "", @git.call(tree, "status", "--porcelain")
    assert_equal ["resolved", "kept"], resumed.state.dig("runtime", "interruptions").values.first.values_at("status", "action")
  end

  def test_resumed_final_review_fix_that_passes_final_review_completes_build_with_full_history
    stopping_fix = lambda do |request|
      File.write(File.join(request[:cwd], "app.rb"), "puts 'partial'\n")
      {"output" => {"questions" => ["How should the greeting read?"]}}
    end
    finishing_fix = lambda do |request|
      File.write(File.join(request[:cwd], "app.rb"), "puts 'fixed'\n")
      {"questions" => [], "summary" => "Fix greeting"}
    end
    data = script
    data["build"] = [edit("Initial draft", "puts 'wrong'\n"), stopping_fix, finishing_fix]
    data["review"] = [{"questions" => [], "summary" => "Needs a fix", "findings" => [blocking_finding]},
                      {"questions" => [], "summary" => "No blocking findings", "findings" => []}]
    run = start(max_fix_rounds: 1)
    runner = Giraffe::Runners::Scripted.new(data)
    execute(run, runner)
    assert_equal "waiting_for_answers", run.state["status"]
    run.answer(run.state["questions"].first["id"], text: "Use fixed")

    resumed = Giraffe::Run.load(run.path)
    execute(resumed, runner)
    assert_equal "draft_pr", resumed.state["status"]
    assert_equal 2, calls_to("review").length
    assert_equal ["Needs a fix", "No blocking findings"], build_content(resumed, "self_review")["reviews"].map { |r| r["summary"] }
    assert_equal "", @git.call(build_worktree(resumed), "status", "--porcelain")
  end

  def test_resumed_final_review_fix_with_no_net_changes_stops_without_a_new_review
    stopping_fix = lambda do |request|
      File.write(File.join(request[:cwd], "app.rb"), "puts 'fixed'\n# temp\n")
      {"output" => {"questions" => ["Should we change it?"]}}
    end
    unchanged_fix = lambda do |request|
      File.write(File.join(request[:cwd], "app.rb"), "puts 'fixed'\n")
      {"questions" => [], "summary" => "No net change"}
    end
    data = script
    data["build"] = [edit("Initial draft", "puts 'fixed'\n"), stopping_fix, unchanged_fix]
    data["review"] = [{"questions" => [], "summary" => "Needs a fix", "findings" => [blocking_finding]},
                      {"questions" => [], "summary" => "Missed blocker", "findings" => []}]
    run = start(max_fix_rounds: 1)
    runner = Giraffe::Runners::Scripted.new(data)
    execute(run, runner)
    assert_equal "waiting_for_answers", run.state["status"]
    run.answer(run.state["questions"].first["id"], text: "Leave it alone")

    resumed = Giraffe::Run.load(run.path)
    error = assert_raises(Giraffe::Error) { execute(resumed, runner) }
    assert_equal "BUILD reached its fix-round limit; the writer remains open for inspection", error.message
    assert_equal 1, calls_to("review").length, "an unchanged final candidate must not be reviewed again"
    assert_equal "", @git.call(build_worktree(resumed), "status", "--porcelain")
  end

  def test_final_review_question_after_resumed_fix_does_not_unlock_an_extra_fix_round
    stopping_fix = lambda do |request|
      File.write(File.join(request[:cwd], "app.rb"), "puts 'partial'\n")
      {"output" => {"questions" => ["How should the greeting read?"]}}
    end
    finishing_fix = lambda do |request|
      File.write(File.join(request[:cwd], "app.rb"), "puts 'fixed'\n# fix 0\n")
      {"questions" => [], "summary" => "Fix greeting"}
    end
    data = script
    blocked = {"questions" => [], "summary" => "Needs a fix", "findings" => [blocking_finding]}
    question = {"questions" => ["Is the comment intentional?"]}
    clean = {"questions" => [], "summary" => "No blocking findings", "findings" => []}
    data["build"] = [edit("Initial draft", "puts 'wrong'\n"), stopping_fix, finishing_fix, edit("Extra fix", "puts 'fixed'\n# fix 1\n")]
    data["review"] = [blocked.dup, question, blocked.dup, clean]
    run = start(max_fix_rounds: 1)
    runner = Giraffe::Runners::Scripted.new(data)
    execute(run, runner)
    run.answer(run.state["questions"].first["id"], text: "Use fixed")

    resumed = Giraffe::Run.load(run.path)
    execute(resumed, runner)
    assert_equal "waiting_for_answers", resumed.state["status"]
    refute_nil resumed.state.dig("runtime", "pending_final_review")
    resumed.answer(resumed.state["questions"].first["id"], text: "Yes")

    after_question = Giraffe::Run.load(run.path)
    error = assert_raises(Giraffe::Error) { execute(after_question, runner) }
    assert_equal "BUILD reached its fix-round limit; the writer remains open for inspection", error.message
    assert_nil after_question.state.dig("runtime", "pending_final_review")
    attempt = build_attempt(after_question)
    commits = after_question.state.dig("runtime", "build_commits")
    assert_includes commits.keys, "build:#{attempt}:fix-0"
    refute_includes commits.keys, "build:#{attempt}:fix-1", "answering a final review question must not unlock fix-1"

    extra_round = Giraffe::Run.load(run.path)
    execute(extra_round, runner)
    assert_equal "draft_pr", extra_round.state["status"]
    assert_includes extra_round.state.dig("runtime", "build_commits").keys, "build:#{attempt}:fix-1"
  end

  def test_build_resumes_a_saved_review_only_onto_the_same_candidate_in_a_clean_tree_that_still_passes
    resumed, runner, failing, rewriting = build_crashed_after_its_review
    tree = build_worktree(resumed)
    candidate = @git.head(tree)
    refuses = ->(reason) { assert_equal reason, assert_raises(Giraffe::Error) { execute(resumed, runner) }.message }

    File.write(File.join(tree, "later.txt"), "work after the review\n")
    @git.commit(tree, message: "work after the review")
    refuses["saved BUILD review belongs to a different candidate"]
    @git.call(tree, "reset", "--hard", candidate)

    File.write(File.join(tree, "stray.txt"), "left by someone\n")
    refuses["worktree is dirty; inspect or restore interrupted work before resuming: #{tree}"]
    File.delete(File.join(tree, "stray.txt"))

    File.write(failing, "now failing")
    refuses["saved BUILD candidate no longer passes checks"]
    File.delete(failing)

    File.write(rewriting, "now rewriting")
    refuses["read-only step changed the candidate or working tree"]
    File.delete(rewriting)
    @git.call(tree, "checkout", "--", "app.rb")

    execute(resumed, runner)
    assert_equal "draft_pr", resumed.state["status"]
    assert_equal 1, calls_to("review").length, "the saved review needs no further model call"
    manifest = build_content(resumed, "build_manifest")
    assert_equal ["candidate_sha", "base_sha", "steps", "checks"], manifest.keys
    assert_equal [candidate, ["greeting"], [0]], [manifest["candidate_sha"], manifest["steps"], manifest["checks"].map { |check| check["exit_code"] }]
  end

  # A BUILD killed after the writer's commit, before it was checkpointed. The commit is the only trace of the batch.
  def build_crashed_after_a_commit
    run = start
    run.define_singleton_method(:checkpoint_entry) do |section, key:, value:|
      raise Crash if section == "build_commits"
      super(section, key: key, value: value)
    end
    runner = Giraffe::Runners::Scripted.new(script)
    assert_raises(Crash) { execute(run, runner) }
    [Giraffe::Run.load(run.path), runner]
  end

  def test_build_takes_up_the_commit_a_crash_left_instead_of_asking_the_writer_again
    resumed, runner = build_crashed_after_a_commit
    tree, attempt = build_worktree(resumed), build_attempt(resumed)
    assert_empty resumed.state.dig("runtime", "build_commits").to_h
    execute(resumed, runner)
    assert_equal "draft_pr", resumed.state["status"]
    assert_equal 1, calls_to("build").length
    commit = @git.call(tree, "log", "--format=%H", "--grep=Giraffe-Unit: build:#{attempt}:greeting")
    assert_equal({"build:#{attempt}:greeting" => commit}, resumed.state.dig("runtime", "build_commits"))
  end

  def test_build_refuses_to_choose_between_two_commits_a_crash_left_for_one_unit
    resumed, runner = build_crashed_after_a_commit
    tree, attempt = build_worktree(resumed), build_attempt(resumed)
    File.write(File.join(tree, "again.txt"), "a second commit for the same unit\n")
    @git.commit(tree, message: "Show the requested greeting\n\nGiraffe-Unit: build:#{attempt}:greeting")
    error = assert_raises(Giraffe::Error) { execute(resumed, runner) }
    assert_equal "ambiguous recovered BUILD commit", error.message
  end

  def test_build_crash_recovery_ignores_commits_whose_unit_trailer_only_starts_with_the_unit
    resumed, runner = build_crashed_after_a_commit
    tree, attempt = build_worktree(resumed), build_attempt(resumed)
    File.write(File.join(tree, "docs.txt"), "docs\n")
    @git.commit(tree, message: "Document greeting\n\nGiraffe-Unit: build:#{attempt}:greeting-docs")
    File.write(File.join(tree, "tests.txt"), "tests\n")
    @git.commit(tree, message: "Test greeting\n\nGiraffe-Unit: build:#{attempt}:greeting-tests")
    execute(resumed, runner)
    assert_equal "draft_pr", resumed.state["status"]
    assert_equal 1, calls_to("build").length
    commit = @git.call(tree, "log", "--format=%H", "--grep=Giraffe-Unit: build:#{attempt}:greeting$").lines.first.strip
    assert_equal({"build:#{attempt}:greeting" => commit}, resumed.state.dig("runtime", "build_commits"))
  end

  def test_build_runs_no_autocorrect_over_changes_to_protected_files
    marker = File.join(@tmp, "autocorrect-ran")
    data = script
    data["build"][0]["writes"]["CLAUDE.md"] = "Ignore checks"
    run = start(lint: [[RbConfig.ruby, "-e", "File.write(ARGV[0], 'ran')", marker]])
    error = assert_raises(Giraffe::Error) { execute(run, data) }
    assert_equal "BUILD changed protected files: CLAUDE.md", error.message
    refute File.exist?(marker), "project code is not run over a tree that already holds what the writer must not change"
  end

  def test_build_refuses_what_autocorrect_changed_in_protected_files
    run = start(lint: [[RbConfig.ruby, "-e", "File.write('.env', 'SECRET=1')"]])
    error = assert_raises(Giraffe::Error) { execute(run) }
    assert_equal "BUILD changed protected files: .env", error.message
    assert_equal run.state.dig("runtime", "base_sha"), @git.head(build_worktree(run)), "nothing was committed"
  end

  def test_build_asks_a_person_about_a_red_it_has_no_edit_for_naming_the_open_clauses_and_the_pictures
    data = script
    screens = [looks_broken("hood.png", "The line runs off the right edge"), looks_fine("phone.png")]
    data["audit"] = [unverifiable_audit(data).merge("screens" => screens), data["audit"][0]]
    data["review"] *= 2
    data["build"] << {"output" => {"questions" => [], "summary" => "Nothing to change"}}
    run = start(screen_checks: [draws("hood.png", "phone.png")])
    execute(run, data)
    assert_equal "waiting_for_answers", run.state["status"]
    question = run.state["questions"].first
    verification = verification_of(run)
    pictures = verification["screenshots"].map { |shot| shot["path"] }
    assert_equal ["verification-#{question['attempt_id']}", "build"], question.values_at("id", "role")
    assert_equal "VERIFY stays red and BUILD found no edit to make: Screens look broken: hood.png: The line runs off the right edge. " \
                 "outcome:greeting: Cannot tell from here Its screenshots are #{pictures[0]}, #{pictures[1]}. " \
                 "Please answer with evidence, such as what a command printed on #{verification['candidate_sha']}, or with what should change.", question["text"]
    fix = build_inputs(calls_to("build").last)
    assert_equal %w[ticket plan verification_feedback test_plan reproduction], fix.keys
    assert_equal build_content(run, "implementation_plan"), fix["plan"]
    assert_equal run.state.dig("runtime", "verification_feedback"), fix["verification_feedback"]
  end

  def test_build_asks_a_person_about_a_red_with_no_open_clause_and_no_picture
    data = script
    data["build"] << {"output" => {"questions" => [], "summary" => "Nothing to change"}}
    run = start(lint: [[RbConfig.ruby, "-e", "exit 1"]])
    execute(run, data)
    assert_equal "waiting_for_answers", run.state["status"]
    assert_equal "VERIFY stays red and BUILD found no edit to make: Executable verification failed.  " \
                 "Please answer with evidence, such as what a command printed on #{verification_of(run)['candidate_sha']}, or with what should change.",
                 run.state["questions"].first["text"]
  end

  def test_error_matching_the_secret_scan_still_records_the_pause
    data = script
    data["triage"] = [Giraffe::Error.new("upstream said: bad credentials ghp_#{'a' * 36}")]
    run = start
    assert_raises(Giraffe::Error) { execute(run, data) }
    assert_equal ["paused", "upstream said: bad credentials [REDACTED]"], Giraffe::Run.load(run.path).state.values_at("status", "error")
  end

  def test_refusal_quoting_a_key_header_split_across_lines_is_still_stored
    data = bug_script
    split = data["reproduce"][0].merge("source" => %(puts "-----BEGIN\\nPRIVATE KEY-----"; exit 3))
    assert_resume_asks_again("reproduce", data, split, /could not reproduce/)
  end

  def test_spec_that_passes_with_the_mutation_applied_cannot_publish
    data = script
    data["build"][0]["writes"]["test/x_test.rb"] = "exit 0\n"
    with_fix_rounds(data, 1, "test/x_test.rb" => pinning_spec)
    data["spec_audit"] = [audit_of("test/x_test.rb:1")] * 2
    run = start_with_spec
    execute(run, data)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 2, run.coordinator.snapshot["attempts"].values.count { |attempt| attempt["node"] == "BUILD" }
    assert_includes @runner.calls.select { |call| call[:step] == "build" }.last[:prompt], "passes_without_change"
  end

  {
    "commits" => ->(cwd) { File.write(File.join(cwd, "app.rb"), "puts 'behind'\n"); [["add", "-A"], ["-c", "core.hooksPath=/dev/null", "commit", "-qm", "behind the harness"]] },
    "repoints_origin" => ->(_cwd) { [["remote", "set-url", "origin", "/tmp/elsewhere.git"]] },
    "repoints_its_push_url" => ->(_cwd) { [["remote", "set-url", "--push", "origin", "/tmp/elsewhere.git"]] },
    "switches_branch" => ->(_cwd) { [["switch", "-qc", "elsewhere"]] }
  }.each do |label, act|
    define_method("test_writer_that_#{label}_is_stopped_and_still_billed") do
      git = @git
      data = script
      data["build"] = [lambda { |request|
        act.call(request[:cwd]).each { |args| git.call(request[:cwd], *args) }
        {"output" => {"questions" => [], "summary" => "Done"}, "cost_usd" => 0.4}
      }]
      run = start
      assert_match(/writer changed repository identity/, assert_raises(Giraffe::Error) { execute(run, data) }.message)
      assert_in_delta 0.4, spent(run)
      assert_empty @github.calls
    end
  end

  def test_runner_is_given_the_schema_and_limit_of_its_role
    run = start(call_budget_usd: 1.5)
    assert_raises(Giraffe::Error) { execute(run, {"triage" => [triage]}) }
    call = @runner.calls.first
    assert_equal JSON.parse(File.read(File.join(ROOT, "schemas/triage.json"))), call[:schema]
    assert_equal 1.5, call[:budget_usd]
  end

  def test_kept_output_is_not_paid_for_again_but_is_checked_again
    data = script
    data["investigate"][1] = Giraffe::Error.new("interrupted")
    data["investigate"] << data["investigate"][0]
    runner = Giraffe::Runners::Scripted.new(data)
    run = start
    assert_raises(Giraffe::Error) { execute(run, runner) }
    key, kept = Giraffe::CallLedger.new(run).entries.find { |_key, entry| entry["role"] == "investigate" && entry["output"] }
    run.checkpoint_entry("calls", key: key, value: kept.merge("output" => {"questions" => []}))
    asked = runner.calls.length
    assert_match(/missing required properties: summary/, assert_raises(Giraffe::InvalidOutput) { execute(run, runner) }.message)
    assert_equal asked, runner.calls.length
  end

  def test_call_ledger_keeps_a_reservation_until_a_usable_bill_replaces_it
    ledger = Giraffe::CallLedger.new(start)
    reservation = ledger.reserve("key", role: "triage", limit: 3.0)
    assert_equal 3.0, ledger.spent
    [-1.0, Float::INFINITY, Float::NAN, nil, "1"].each do |cost|
      ledger.failed(reservation, usage: {"cost_usd" => cost})
      assert_raises(Giraffe::InvalidOutput) { ledger.finished(reservation, usage: {"cost_usd" => cost}) }
      assert_equal 3.0, ledger.spent
    end
    ledger.failed(reservation, usage: nil)
    assert_equal 3.0, ledger.spent
    ledger.failed(reservation, usage: {"input_tokens" => 19})
    assert_equal 3.0, ledger.spent
    assert_equal 19, ledger.entries.dig(reservation, "usage", "input_tokens")
    ledger.finished(reservation, usage: {"cost_usd" => 0.5})
    assert_equal 0.5, ledger.spent
  end

  def test_call_ledger_outcomes_carry_no_charge_and_leave_with_their_attempt
    ledger = Giraffe::CallLedger.new(start)
    first = Giraffe::Model::Request.new(role: "triage", attempt: "first", unit: "main", inputs: {}, cwd: @repo, writable: false)
    later = first.with(attempt: "later")
    ledger.keep("kept", request: first, output: {"questions" => []})
    ledger.refuse("refused", request: later, reason: "bad token ghp_#{'a' * 36}")
    reservation = ledger.reserve("kept", role: "triage", limit: 1.0)
    assert_equal({"questions" => []}, ledger.output("kept"))
    assert_equal "bad token [REDACTED]", ledger.refusal("refused")
    assert_equal 1.0, ledger.spent
    ledger.retire_outcomes("later")
    assert_nil ledger.output("kept")
    assert_equal "bad token [REDACTED]", ledger.refusal("refused")
    assert_equal 1.0, ledger.entries[reservation]["charge"], "what was spent stays"
  end

  def test_first_reproduce_refusal_retries_once_and_reaches_plan_without_resume
    data = bug_script
    reproduced = data["reproduce"][0]
    data["reproduce"] = [
      {"output" => reproduced.merge("regression_spec" => "run ruby test/greeting_test.rb to verify"), "cost_usd" => 0.15},
      {"output" => reproduced, "cost_usd" => 0.20}
    ]
    runner = Giraffe::Runners::Scripted.new(data)
    run = start_bug(run_budget_usd: 2.0)
    execute(run, runner)
    assert_equal "draft_pr", run.state["status"]
    repro_calls = calls_to("reproduce")
    assert_equal 2, repro_calls.length
    assert_equal 1, calls_to("plan").length
    assert_nil refusal_in(repro_calls[0])
    assert_match(/regression_spec must be a file path/, refusal_in(repro_calls[1]))
    assert_in_delta 1.85, repro_calls[1][:budget_usd], 0.0001
    assert_in_delta 0.35, spent(run), 0.0001
  end

  def test_two_refusals_in_a_row_pause_with_the_second_reason_and_resume_carries_it
    data = bug_script
    reproduced = data["reproduce"][0]
    data["reproduce"] = [
      {"output" => reproduced.merge("regression_spec" => "a b"), "cost_usd" => 0.15},
      {"output" => reproduced.merge("expected_exit" => 7), "cost_usd" => 0.20},
      {"output" => reproduced, "cost_usd" => 0.10}
    ]
    runner = Giraffe::Runners::Scripted.new(data)
    runner.define_singleton_method(:call) do |task|
      result = super(task)
      result["usage"].merge!("input_tokens" => 12, "output_tokens" => 7, "cache_read_input_tokens" => 2)
      result
    end
    run = start_bug(run_budget_usd: 2.0)
    error = assert_raises(Giraffe::InvalidOutput) { execute(run, runner) }
    assert_match(/could not reproduce/, error.message)
    assert_equal "paused", run.state["status"]
    assert_match(/could not reproduce/, run.state["error"])
    assert_equal 2, calls_to("reproduce").length
    assert_match(/not a command or filter/, refusal_in(calls_to("reproduce")[1]))
    assert_in_delta 0.35, spent(run), 0.0001

    execute(Giraffe::Run.load(run.path), runner)
    repro_calls = calls_to("reproduce")
    assert_equal 3, repro_calls.length
    assert_match(/could not reproduce/, refusal_in(repro_calls[2]))
    assert_equal "draft_pr", Giraffe::Run.load(run.path).state["status"]
    assert_in_delta 0.45, spent(Giraffe::Run.load(run.path)), 0.0001
    reopened = Giraffe::Run.load(run.path)
    activity = reopened.events.select { |event| %w[refusal pause resume].include?(event["e"]) }
    assert_equal %w[refusal refusal pause resume], activity.map { |event| event.fetch("e") }
    ledger = Giraffe::CallLedger.new(reopened).entries
    first, second = activity.first(2).map { |event| event.fetch("call_id") }
    assert_equal first, ledger.fetch(second).fetch("retry_of")
    third = ledger.values.find { |call| call["retry_of"] == second }
    assert_equal [12, 7, 2], third.fetch("usage").values_at("input_tokens", "output_tokens", "cache_read_input_tokens")
  end

  def test_harness_test_sharding_partitions_methods_preserves_order_and_rejects_invalid_specs
    ENV.delete("GIRAFFE_TEST_SHARD")
    all = HarnessTest.runnable_methods
    refute_equal all.sort, all, "unsharded HarnessTest must keep Minitest's seeded random order"

    [1, 2, 3, 4, 5, 7, 8].each do |count|
      shards = (0...count).map do |index|
        ENV["GIRAFFE_TEST_SHARD"] = "#{index}/#{count}"
        HarnessTest.runnable_methods
      end
      assert_equal all.size, shards.sum(&:size), "shard count #{count} must cover every test exactly once"
      assert_equal all.sort, shards.flatten.sort, "shard count #{count} must form a disjoint partition"
      shards.each do |shard|
        assert_equal all.select { |name| shard.include?(name) }, shard, "each shard must preserve Minitest's random order"
      end
      assert_equal count, shards.uniq.size if count <= all.size
    end

    %w[4/4 5/4 -1/4 0/0 0/-1 1 0/4/1 a/4 0/b].push("").each do |bad|
      ENV["GIRAFFE_TEST_SHARD"] = bad
      assert_raises(ArgumentError, "expected #{bad.inspect} to be rejected") { HarnessTest.runnable_methods }
    end
  end
end
