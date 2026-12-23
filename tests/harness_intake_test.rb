# frozen_string_literal: true

require_relative "support/harness_fixture"

class HarnessDraftPathTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_full_draft_path_uses_graph_exact_candidate_and_recoverable_temper_copy
    run, candidate = assert_candidate
    view, graph, observed = assert_view(run: run, candidate: candidate)
    assert_observed_for_full_draft_path_uses(observed: observed, candidate: candidate, run: run, graph: graph)
    draft_path_assert_events(view: view, graph: graph)
  end

  private def assert_candidate
    run, snapshot = draft_path_assert_snapshot
    candidate = assert_terminal(snapshot: snapshot, run: run)
    assert_full_draft_path(run)
    assert_published(run: run, snapshot: snapshot)
    [run, candidate]
  end

  private def assert_view(run:, candidate:)
    view, graph = draft_path_assert_nodes(run)
    observed = draft_path_assert_candidate_sha(run: run, candidate: candidate)
    draft_path_assert_artifacts(graph: graph, observed: observed)
    [view, graph, observed]
  end

  private def assert_observed_for_full_draft_path_uses(observed:, candidate:, run:, graph:)
    expected, latest = draft_path_assert_publication(observed: observed, candidate: candidate, run: run, graph: graph)
    draft_path_assert_actions(latest: latest, expected: expected, run: run)
  end

  private def draft_path_assert_snapshot
    run = start(store: "mirrored")
    execute(run)
    assert_equal "draft_pr", run.state["status"]
    snapshot = run.coordinator.snapshot
    [run, snapshot]
  end

  private def assert_terminal(snapshot:, run:)
    refute snapshot["terminal"], "publishing a draft cannot finish CI and bot gates"
    candidate = snapshot["published"]["candidate_sha"]
    assert_equal candidate, git.call(repo, "rev-parse", "refs/remotes/origin/giraffe/#{run.id}")
    assert_equal 1, github.calls.length
    candidate
  end

  private def assert_full_draft_path(run)
    reader = runner.calls.find { |call| call[:step] == "audit" }
    refute_includes reader[:prompt], "Change greeting and preserve input behavior"
    refute reader[:writable]
    execute(Giraffe::Run.load(run.path), data: {})
    assert_equal 1, github.calls.length
  end

  private def assert_published(run:, snapshot:)
    remote = remote_of(run)
    target = File.join(tmp, "restored/run.jsonl")
    remote.hydrate(target)
    restored = PrGraph::Coordinator.new(execution_path: target, run_id: run.id, session: run.state["session"]).snapshot
    assert_equal snapshot["published"], restored["published"]
  end

  private def draft_path_assert_nodes(run)
    view = Giraffe::GraphView.new(run)
    graph = view.snapshot
    assert_equal "completed", graph["nodes"].find { |n| n["id"] == "PUBLISH" }["status"]
    assert_equal "runnable", graph["nodes"].find { |n| n["id"] == "CI-WATCH" }["status"]
    [view, graph]
  end

  private def draft_path_assert_candidate_sha(run:, candidate:)
    observed = cli("observe", run.id, "--runs-dir", run.config["runs_dir"]).fetch("run")
    refute observed["terminal"]
    assert_equal "draft_pr", observed["status"]
    assert_equal candidate, observed["candidate_sha"]
    observed
  end

  private def draft_path_assert_artifacts(graph:, observed:)
    assert_equal graph["nodes"].map { |n| [n["id"], n["status"]] }, observed["nodes"].map { |n| [n["id"], n["status"]] }
    publish = observed["nodes"].find { |node| node["id"] == "PUBLISH" }
    attempt = publish["attempts"].last
    assert_equal "completed", attempt["result"]
    assert_equal attempt["attempt_id"], publish["artifacts"].last.fetch("attempt_id")
  end

  private def draft_path_assert_publication(observed:, candidate:, run:, graph:)
    assert_equal 12, observed["events"].find { |event| event["e"] == "publish" }.fetch("pr")
    expected = {"repository" => "example/app", "number" => 12, "head_sha" => candidate, "github_com" => true}
    assert_equal expected, observed["publication"]
    latest = cli("observe", run.id, "--runs-dir", run.config["runs_dir"], "--after", graph["cursor"].to_s).fetch("run")
    [expected, latest]
  end

  private def draft_path_assert_actions(latest:, expected:, run:)
    assert_empty latest["events"]
    assert_equal expected, latest["publication"], "a refresh must retain the draft independently of the event page"
    require_relative "../lib/giraffe/control"
    live = Giraffe::Control.new(run.config).call("action" => "observe", "id" => run.id).fetch("run")
    assert_equal %w[sync promote], live["actions"], "a confirmed mirrored draft can sync or promote to Done, but cannot be cancelled"
  end

  private def draft_path_assert_events(view:, graph:)
    assert_empty view.events(after: graph["cursor"])["events"]
    assert_raises(Giraffe::Error) { view.events(after: graph["cursor"] + 1) }
  end
end

class HarnessQuestionsTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_questions_park_and_answer_creates_fresh_context
    run, runner = questions_read_runner
    questions_assert_runner(run: run, runner: runner)
    questions_assert_role(run: run, runner: runner)
  end

  private def questions_read_runner
    run = start(**investigating)
    data = {"triage" => [{"questions" => ["Which greeting?"]}, triage],
            "investigate" => [{"questions" => ["Which prior art should I use?"]}]}
    runner = Giraffe::Runners::Scripted.new(data)
    [run, runner]
  end

  private def questions_assert_runner(run:, runner:)
    question_id = pause_for_first_question(run, runner: runner)
    run.answer(question_id, text: "Use fixed")
  end

  private def pause_for_first_question(run, runner:)
    execute(run, data: runner)
    assert_equal "waiting_for_answers", run.state["status"]
    refute File.directory?(File.join(run.directory, "worktree"))
    run.state["questions"].first["id"]
  end

  private def questions_assert_role(run:, runner:)
    execute(run, data: runner)
    assert_equal "investigate", run.state["questions"].first["role"]
    calls = runner.calls.select { |call| call[:step] == "triage" }
    assert_equal 2, calls.length
    assert_includes calls.last[:prompt], "Use fixed"
  end
end

class HarnessInvestigationScopeTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_investigate_selects_one_disjunctive_alternative_for_verify
    data, alternatives = read_alternatives
    run, question = investigate_scope(start(**investigating), data: data, directive: "scope choose outcome:greeting A") do |parked, open_question|
      assert_answers(open_question: open_question, parked: parked)
    end
    assert_alternatives(run: run, alternatives: alternatives, question: question)
  end

  private def assert_answers(open_question:, parked:)
    id = open_question.fetch("id")
    error = assert_raises(Giraffe::Error) { parked.answer(id, text: "scope choose outcome:greeting C") }
    assert_includes error.message, "unknown alternative C"
    refute parked.state.fetch("answers").key?(id)
  end

  private def assert_alternatives(run:, alternatives:, question:)
    audit = assert_statement(run: run, alternatives: alternatives)
    unmet = assert_clause_id(audit: audit, question: question, run: run)
    assert_unmet(unmet: unmet, run: run)
  end

  private def read_alternatives
    data = script
    alternatives = [{"id" => "A", "statement" => "The greeting uses the new wording."},
                    {"id" => "B", "statement" => "The existing greeting gets a correction notice."}]
    data["triage"][0].dig("outcome_register", "positive_postconditions").first["alternatives"] = alternatives
    [data, alternatives]
  end

  private def assert_statement(run:, alternatives:)
    assert_equal "draft_pr", run.state["status"]
    prompt = runner.calls.find { |call| call[:step] == "audit" }.fetch(:prompt)
    assert_includes prompt, alternatives.first.fetch("statement")
    refute_includes prompt, alternatives.last.fetch("statement")
    audit = verification_of(run).fetch("ac_audit")
  end

  private def assert_clause_id(audit:, question:, run:)
    assert_equal clauses, audit.fetch("clauses").map { |row| row["clause_id"] }
    ruling = audit.fetch("scope_rulings").first
    assert_equal ["choose", "outcome:greeting", "A", question["id"]], ruling.values_at("action", "clause_id", "alternative_id", "question_id")

    unmet = copy(verification_of(run))
  end

  private def assert_unmet(unmet:, run:)
    unmet["ac_audit"]["clauses"][0] = {"clause_id" => clauses.first, "verdict" => "unmet", "reason" => "The selected greeting is absent."}
    error = assert_raises(PrGraph::AcAuditContract::AuditError) do
      run.coordinator.validate_verification!(unmet, worktree: build_worktree(run))
    end
    assert_includes error.message, "unmet criteria: outcome:greeting"
  end
end

class HarnessInvestigationWaiverTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_investigate_waiver_passes_verify_with_operator_attribution_after_reload
    run, verification, ruling = assert_verification
    assert_ruling(ruling: ruling, verification: verification, run: run)
  end

  private def assert_verification
    data, reason = read_reason
    run, question, verification = investigation_scope_assert_failures(data: data, reason: reason)
    ruling = investigation_scope_assert_attempt_id(verification: verification, reason: reason, question: question, run: run)
    [run, verification, ruling]
  end

  private def assert_ruling(ruling:, verification:, run:)
    coverage = assert_covered_outcomes(ruling: ruling, verification: verification, run: run)
    waived_coverage = assert_clauses(coverage)
    forged = investigation_scope_assert_node(waived_coverage: waived_coverage, ruling: ruling, verification: verification)
    assert_forged(forged: forged, run: run)
  end

  private def read_reason
    data = script
    data["audit"][0]["clauses"].last.replace("clause_id" => clauses.last, "verdict" => "unmet", "reason" => "Input behavior changed.")
    reason = "The operator accepted the input change."
    data["plan"][0].dig("test_plan", "coverage").last.replace("outcome_id" => clauses.last, "status" => "uncovered", "reason" => reason)
    [data, reason]
  end

  private def investigation_scope_assert_failures(data:, reason:)
    run, question = investigate_scope(start(**investigating), data: data, directive: "scope waive constraint:input -- #{reason}")
    verification = verification_of(run)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 0, verification["failures"]
    [run, question, verification]
  end

  private def investigation_scope_assert_attempt_id(verification:, reason:, question:, run:)
    waived = verification.dig("ac_audit", "clauses").last
    assert_equal({"clause_id" => clauses.last, "verdict" => "waived", "reason" => reason, "question_id" => question["id"]}, waived)
    ruling = run.state.dig("answers", question["id"], "scope_rulings").first
    assert_equal question.fetch("attempt_id"), ruling["attempt_id"]
    ruling
  end

  private def assert_covered_outcomes(ruling:, verification:, run:)
    assert_equal [ruling], verification.dig("ac_audit", "scope_rulings")
    verification_record = run.coordinator.snapshot.fetch("artifacts").find { |row| row["family"] == "verification" }
    assert_equal [clauses.first], verification_record.fetch("covered_outcomes")
    coverage = run.coordinator.snapshot.fetch("outcome_coverage")
  end

  private def assert_clauses(coverage)
    assert_equal [clauses.last], coverage.fetch("waived")
    assert_empty coverage.fetch("uncovered")
    assert_equal "covered", coverage.dig("clauses", clauses.first, "state")
    waived_coverage = coverage.dig("clauses", clauses.last)
  end

  private def investigation_scope_assert_node(waived_coverage:, ruling:, verification:)
    assert_equal "waived", waived_coverage.fetch("state")
    assert_equal ruling.slice("reason", "question_id", "attempt_id", "answer_revision"), waived_coverage.fetch("waiver")
    assert_equal ["BUILD"], waived_coverage.fetch("supports").map { |row| row.fetch("node") }.uniq

    forged = copy(verification)
  end

  private def assert_forged(forged:, run:)
    forged.dig("ac_audit", "clauses").last["question_id"] = "different-answer"
    error = assert_raises(PrGraph::AcAuditContract::AuditError) do
      run.coordinator.validate_verification!(forged, worktree: build_worktree(run))
    end
    assert_includes error.message, "do not match the operator"
  end
end

class HarnessIndependentReviewTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_workflow_independent_review_holds_publish_for_a_blocking_finding
    data, finding, run = read_finding
    observed = independent_review_assert_observed(run: run, data: data, finding: finding)
    independent_review_assert_error(observed: observed, finding: finding, run: run)
    assert_empty github.calls
  end

  private def read_finding
    data = script
    finding = {"id" => "greeting", "severity" => "blocking", "file" => "app.rb", "reason" => "Check the name"}
    data["review"] << {"questions" => [], "summary" => "Possible regression", "findings" => [finding]}
    run = start(workflow: {"nodes" => [workflow_node("review", before: "PUBLISH", prompt: "Check name handling")]})
    [data, finding, run]
  end

  private def independent_review_assert_observed(run:, data:, finding:)
    error = assert_raises(Giraffe::Error) { execute(run, data: data) }
    assert_includes error.message, "1 blocking finding in app.rb"
    refute_includes error.message, finding["reason"]
    observed = cli("observe", run.id, "--runs-dir", run.config["runs_dir"]).fetch("run")
  end

  private def independent_review_assert_error(observed:, finding:, run:)
    assert_includes observed["error"], "app.rb"
    refute_includes JSON.generate(observed), finding["reason"]
    assert_equal "paused", run.state["status"]
    assert_equal "failed", run.state.dig("runtime", "workflow_progress", "w-review", "status")
    assert_raises(PrGraph::Coordinator::CoordinatorError) { run.coordinator.start("PUBLISH", worktree: File.join(run.directory, "worktree")) }
  end
end

class HarnessStepContextTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_a_step_object_does_its_node_through_its_context_and_the_other_steps_carry_on
    probe = ProbeStep.new(triage.merge("ticket" => ticket))
    step_factory = Class.new
    step_factory.define_singleton_method(:new) { probe }
    assert_step(step_factory, probe: probe)
  end

  class ProbeStep
    attr_reader :context

    def initialize(brief) = @brief = brief

    def call(given)
      @context = given
      record_triage(given)
      given.finish
    end

    private

    attr_reader :brief

    def record_triage(given)
      given.put("triage_brief", content: brief)
      given.checkpoint("probe", value: "seen")
    end
  end

  private def assert_step(step, probe:)
    run, checks = step_context_assert_checks(step)
    assert_node_for_step_object_does_node(context: probe.context, run: run, checks: checks)
    assert_step_object_does(run)
  end

  private def step_context_assert_checks(step)
    run = start
    checks = Giraffe::Checks.new(run.config, command: command)
    with_step(:Triage, step: step) { execute(run, data: script.except("triage"), checks: checks) }
    assert_equal "draft_pr", run.state["status"]
    [run, checks]
  end

  private def assert_node_for_step_object_does_node(context:, run:, checks:)
    assert_equal "TRIAGE", context.node
    assert_equal run.coordinator.snapshot["attempts"].find { |_id, row| row["node"] == "TRIAGE" }.first, context.attempt
    assert_same run, context.run
    assert_same checks, context.checks
    assert_same github, context.github
  end

  private def assert_step_object_does(run)
    assert_equal "seen", run.state.dig("runtime", "probe")
    refute runner.calls.any? { |call| call[:step] == "triage" }, "the mixin method ran as well"
  end

  def test_a_run_gets_the_runner_its_configuration_names
    assert_instance_of Giraffe::Runners::Claude, Giraffe::Runners.for(start(runner: "claude"), command: command)
    assert_instance_of Giraffe::Runners::Scripted, Giraffe::Runners.for(start(runner: "scripted"), command: command)
  end

  def test_a_context_puts_what_its_attempt_already_put_once_and_refuses_different_evidence
    run, context, brief = step_context_read_context
    step_context_assert_family(context: context, brief: brief, run: run)
  end

  private def step_context_read_context
    run = start
    services = Giraffe::Services.new(git: git, checks: nil, github: github, model: nil)
    context = Giraffe::StepContext.new(run: run, services: services, node: "TRIAGE", attempt: run.coordinator.start("TRIAGE").fetch("attempt_id"))
    brief = triage.merge("ticket" => ticket)
    [run, context, brief]
  end

  private def step_context_assert_family(context:, brief:, run:)
    2.times { context.put("triage_brief", content: brief) }
    assert_equal 1, run.coordinator.snapshot["artifacts"].count { |row| row["family"] == "triage_brief" }
    error = assert_raises(Giraffe::Error) { context.put("triage_brief", content: brief.merge("summary" => "changed")) }
    assert_equal "recovery would replace triage_brief with different evidence", error.message
  end

  def test_extra_evidence_is_bound_to_the_current_candidate
    run, services, open_attempt = read_services
    assert_open_attempt(open_attempt: open_attempt, run: run, services: services)
  end

  CandidateView = Data.define(:journal, :candidate) do
    extend Forwardable

    def_delegator :journal, :put_artifact

    def snapshot
      state = journal.snapshot
      manifest = {"family" => "build_manifest", "status" => "current", "candidate_sha" => candidate}
      state.merge("artifacts" => state.fetch("artifacts") + [manifest])
    end
  end

  EvidenceRun = Data.define(:path, :coordinator)

  private def assert_open_attempt(open_attempt:, run:, services:)
    at = ->(candidate, attempt = open_attempt) { context_at(candidate, run: run, services: services, attempt: attempt) }
    assert_at_for_extra_evidence_bound_current(at: at, run: run)
  end

  private def context_at(candidate, run:, services:, attempt:)
    projected = CandidateView.new(journal: run.coordinator, candidate: candidate)
    fixture = EvidenceRun.new(path: run.path, coordinator: projected)
    Giraffe::StepContext.new(run: fixture, services: services, node: "TRIAGE", attempt: attempt)
  end

  private def assert_at_for_extra_evidence_bound_current(at:, run:)
    brief = assert_family_for_extra_evidence_bound_current(at: at, run: run)

    assert_at(at: at, brief: brief)
  end

  private def read_services
    run = start
    services = Giraffe::Services.new(git: git, checks: nil, github: github, model: nil)
    open_attempt = run.coordinator.start("TRIAGE").fetch("attempt_id")
    [run, services, open_attempt]
  end

  private def assert_family_for_extra_evidence_bound_current(at:, run:)
    brief = triage.merge("ticket" => ticket)
    error = assert_raises(Giraffe::Error) { at.call("b" * 40).put("triage_brief", content: brief, extra: true, candidate: "a" * 40) }
    assert_match(/not the current candidate/, error.message)
    assert_empty run.coordinator.snapshot["artifacts"].select { |row| row["family"] == "triage_brief" }
    brief
  end

  private def assert_at(at:, brief:)
    at.call("a" * 40).put("triage_brief", content: brief, extra: true, candidate: "a" * 40)
    # A later attempt only reads, so it needs no open attempt of its own.
    later = at.call("b" * 40, "a-later-attempt")
    assert_nil later.previous_artifact("triage_brief", extra: true), "proof for the earlier candidate was reused"
    assert_equal brief, later.previous_artifact("triage_brief")
    assert_equal brief, at.call("a" * 40, "a-later-attempt").previous_artifact("triage_brief", extra: true)
  end
end

class HarnessInputSafetyTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_dirty_primary_checkout_does_not_block_isolated_worktree_and_stays_untouched
    scratch = File.join(repo, "unrelated.txt").tap { |path| File.write(path, "private work") }
    run = start
    assert_raises(Giraffe::Error) { execute(run, data: script.merge("plan" => [Giraffe::Error.new("stopped after worktree")])) }
    assert_equal ["private work", false], [File.read(scratch), File.exist?(File.join(run.directory, "worktree", "unrelated.txt"))]
  end

  def test_the_steps_before_build_put_what_the_later_steps_read_and_ask_what_their_prompts_expect
    base, data, run = assert_base
    brief = assert_brief(run: run, base: base, data: data)
    assert_equal [{"ticket" => ticket, "triage" => brief, "investigation" => kept_artifact(run, family: "investigation_report"),
                   "reproduction" => kept_artifact(run, family: "repro_report"), "screen_checks" => [["true"]]}], inputs_of_calls_to("plan")
  end

  private def assert_base
    base, data = read_base
    run = assert_steps_build_put(data)
    [base, data, run]
  end

  private def assert_brief(run:, base:, data:)
    tree, brief = assert_family_for_steps_build_put_what(run)
    assert_investigate(brief: brief, run: run, base: base, data: data)
    assert_test_plan(base: base, run: run, data: data)
    input_safety_assert_tree(tree: tree, brief: brief)
    brief
  end

  private def read_base
    File.write(File.join(repo, "app.rb"), "puts 'not pushed'\n")
    git.commit(repo, message: "ahead of origin/main")
    base = git.call(repo, "rev-parse", "origin/main")
    data = script
    [base, data]
  end

  private def assert_steps_build_put(data)
    data["investigate"] = %w[ticket prior_art codebase].map { |perspective| {"questions" => [], "summary" => "Read the #{perspective}", "findings" => []} }
    data["build"] = [Giraffe::Error.new("stopped at BUILD")]
    run = start(screen_checks: [["true"]], **investigating)
    assert_equal "stopped at BUILD", assert_raises(Giraffe::Error) { execute(run, data: data) }.message
    run
  end

  private def assert_family_for_steps_build_put_what(run)
    tree = File.join(run.directory, "worktree")
    brief = triage.merge("ticket" => ticket)
    assert_equal %w[triage_brief worktree_manifest investigation_report repro_report implementation_plan test_plan],
                 run.coordinator.snapshot["artifacts"].map { |row| row["family"] }
    [tree, brief]
  end

  private def assert_investigate(brief:, run:, base:, data:)
    assert_equal brief, kept_artifact(run, family: "triage_brief")
    assert_equal({"branch" => "giraffe/#{run.id}", "base_sha" => base}, kept_artifact(run, family: "worktree_manifest"))
    assert_equal base, run.state.dig("runtime", "base_sha"), "the base the worktree was cut from is kept for the steps after it"
    assert_equal({"reports" => %w[ticket prior_art codebase].zip(data["investigate"]).to_h}, kept_artifact(run, family: "investigation_report"))
  end

  private def assert_test_plan(base:, run:, data:)
    assert_equal({"status" => "not_applicable", "base_sha" => base, "reason" => "Ticket triage identifies a feature, not a reported defect."},
                 kept_artifact(run, family: "repro_report"))
    assert_equal data["plan"][0]["implementation_plan"], kept_artifact(run, family: "implementation_plan")
    assert_equal data["plan"][0]["test_plan"], kept_artifact(run, family: "test_plan")
    assert_equal false, run.state.dig("runtime", "ui")
  end

  private def input_safety_assert_tree(tree:, brief:)
    assert_equal [["triage", repo, false], *[["investigate", tree, false]] * 3, ["plan", tree, false], ["build", tree, true]],
                 runner.calls.map { |call| call.values_at(:step, :cwd, :writable) }
    assert_equal [{"ticket" => ticket}], inputs_of_calls_to("triage")
    assert_equal expected_investigate_inputs(brief), inputs_of_calls_to("investigate")
  end

  private def expected_investigate_inputs(brief)
    scope = {"scope_clauses" => [{"id" => "outcome:greeting"}, {"id" => "constraint:input"}], "declared_gap_ids" => []}
    %w[ticket prior_art codebase].map { |perspective| {"ticket" => ticket, "perspective" => perspective, "triage" => brief}.merge(scope) }
  end
end

class HarnessModelInputSafetyTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_read_only_model_mutation_is_refused
    run = start
    data = script
    data["triage"] = [lambda { |request| File.write(File.join(request[:cwd], "app.rb"), "changed"); triage }]
    assert_raises(Giraffe::Error) { execute(run, data: data) }
    assert_empty github.calls
  end

  def test_invalid_model_output_cannot_advance
    assert_node_for_invalid_model_output_cannot
    assert_empty github.calls
  end

  private def assert_node_for_invalid_model_output_cannot
    run = start
    invalid = {"output" => {"questions" => [], "summary" => "thin"}, "cost_usd" => 0.12}
    assert_raises(Giraffe::InvalidOutput) { execute(run, data: {"triage" => [invalid, invalid]}) }
    assert_equal ["TRIAGE"], run.coordinator.snapshot["attempts"].values.map { |row| row["node"] }
    assert_equal 0.24, spent(run), "both refused calls still cost what they reported"
  end

  def test_state_carrying_a_secret_is_refused_as_a_harness_error
    error = assert_raises(Giraffe::Error) { Giraffe::Run.start(config, ticket: ticket.merge("description" => "token ghp_#{'a' * 36}")) }
    assert_match(/secret pattern/, error.message)
  end

  def test_check_excerpt_cut_inside_a_character_is_still_json
    checks = Giraffe::Checks.new(config, command: command)
    result = checks.run(tmp, commands: [[RbConfig.ruby, "-e", 'print "é" * 7000 + "x"']]).first
    assert JSON.generate(result)
  end

  def test_unsafe_configuration_is_refused_before_execution
    assert_rspec
    assert_unsafe_configuration_refused
  end

  private def assert_rspec
    assert_raises(Giraffe::Error) { config(checks: []) }
    assert_raises(Giraffe::Error) { config(dryRun: true) }
    assert_match(/spec_command/, assert_raises(Giraffe::Error) { config(spec_command: []) }.message)
    assert_match(/naming \{spec\}/, assert_raises(Giraffe::Error) { config(spec_command: ["rspec"]) }.message)
    assert_match(/naming \{spec\}/, assert_raises(Giraffe::Error) { config(spec_command: ["{spec}", 1]) }.message)
  end

  private def assert_unsafe_configuration_refused
    assert_match(/--flag=\{line\}/, assert_raises(Giraffe::Error) { config(spec_command: ["rspec", "{spec}", "--line", "{line}"]) }.message)
    assert_match(/screen_checks/, assert_raises(Giraffe::Error) { config(screen_checks: "npm run horde") }.message)
  end
end

class HarnessSchemaValidationTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_one_of_reports_what_each_shape_lacks_and_refuses_an_output_fitting_both
    refusal, either = assert_refusal
    assert_refusal_for_one_reports_what_each(refusal: refusal, either: either)
  end

  private def assert_refusal
    refusal = ->(schema, value) { assert_raises(Giraffe::InvalidOutput) { Giraffe::Schema.validate!(value, schema: schema) }.message }
    either = {"oneOf" => [{"type" => "object", "required" => ["a"]}, {"type" => "object", "required" => ["b"]}]}
    assert_equal({"a" => 1}, Giraffe::Schema.validate!({"a" => 1}, schema: either))
    assert_equal "output must match exactly one of: object at root is missing required properties: a OR object at root is missing required properties: b", refusal[either, {}]
    [refusal, either]
  end

  private def assert_refusal_for_one_reports_what_each(refusal:, either:)
    assert_match(/does not match exactly one/, refusal[either, {"a" => 1, "b" => 1}])
    long = {"oneOf" => [{"type" => "array", "items" => {"type" => "string"}}, {"type" => "object"}]}
    assert_equal 8, refusal[long, Array.new(20, 1)].scan("is not a string").length, "a refusal stays short enough to store"
  end

  def test_a_schema_json_schemer_calls_invalid_is_refused
    assert_equal({"type" => "object"}, Giraffe::Schema.check!({"type" => "object"}))
    error = assert_raises(Giraffe::InvalidOutput) { Giraffe::Schema.check!({"type" => "bogus"}) }
    assert_match(%r{\Ainvalid schema: .*`/type`}, error.message)
  end
end
