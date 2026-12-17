# frozen_string_literal: true

require_relative "support/harness_fixture"

class HarnessReadOnlyVerifierTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_verifier_that_changes_tracked_file_cannot_publish
    read_only_verifier_assert_checks(TamperingVerifier.new)
  end

  class TamperingVerifier
    def initialize = @calls = 0

    def run(cwd, commands:, **)
      return [] if commands.empty?
      @calls = calls + 1
      File.write(File.join(cwd, "app.rb"), "puts 'tampered'\n") if calls == 2
      [{"command" => ["check"], "exit_code" => 0, "excerpt" => "ok"}]
    end

    private

    attr_reader :calls
  end



  private def read_only_verifier_assert_checks(checks)
    run = start
    error = assert_raises(Giraffe::Error) { execute(run, data: script, checks: checks) }
    assert_match(/read-only step/, error.message)
    assert_empty github.calls
  end
end

class HarnessCheckReportingTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_check_past_its_limits_is_a_failed_check
    checks = Giraffe::Checks.new(config(check_timeout: 1), command: command)
    slow, noisy = checks.run(tmp, commands: [[RbConfig.ruby, "-e", "sleep 30"], [RbConfig.ruby, "-e", 'print "x" * 3_000_000']])
    assert_equal [124, 124], [slow["exit_code"], noisy["exit_code"]]
    assert_match(/timed out/, slow["excerpt"])
    assert_match(/exceeds/, noisy["excerpt"])
  end

  def test_check_output_never_carries_a_token
    checks = Giraffe::Checks.new(config, command: command)
    result = checks.run(tmp, commands: [[RbConfig.ruby, "-e", %(puts "before ghp_" + "a" * 36 + " after")]]).first
    assert_equal "before [REDACTED] after\n", result["excerpt"]
  end

  def test_cutting_check_output_cannot_leave_part_of_a_token
    checks = Giraffe::Checks.new(config, command: command)
    result = checks.run(tmp, commands: [[RbConfig.ruby, "-e", %(print "ghp_" + "a" * 36 + "." * 11_990)]]).first
    assert_equal "[REDACTED]#{'.' * 11_990}", result["excerpt"]
    result = checks.run(tmp, commands: [[RbConfig.ruby, "-e", %(print "." * 20_000 + "end")]]).first
    assert_equal "#{'.' * 11_997}end", result["excerpt"]
  end
end

class HarnessVerifyAnswersTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_unverifiable_audit_asks_a_person_and_resumes_verify_directly
    runner, run = verify_answers_read_runner
    question = verify_answers_assert_text(run: run, runner: runner)
    assert_text_for_unverifiable_audit_asks_person(question: question, run: run, runner: runner)
    verify_answers_assert_node(runner: runner, run: run)
  end

  private def verify_answers_read_runner
    data = script
    data["audit"] = [unverifiable_audit(data), data["audit"][0]]
    runner = Giraffe::Runners::Scripted.new(data)
    run = start
    [runner, run]
  end

  private def verify_answers_assert_text(run:, runner:)
    execute(run, data: runner)
    assert_equal "waiting_for_answers", run.state["status"]
    question = run.state["questions"].first
    assert_includes question["text"], "Cannot tell from here"
    question
  end

  private def assert_text_for_unverifiable_audit_asks_person(question:, run:, runner:)
    assert_includes question["text"], git.head(build_worktree(run))
    assert_equal 1, runner.calls.count { |call| call[:step] == "audit" }
    run.answer(question["id"], text: "The browser suite passed on this candidate")
    execute(run, data: runner)
    assert_equal "draft_pr", run.state["status"]
  end

  private def verify_answers_assert_node(runner:, run:)
    assert_includes runner.calls.select { |call| call[:step] == "audit" }.last[:prompt], "browser suite passed"
    assert_equal 1, calls_to("build").size
    assert_equal 1, calls_to("review").size
    assert_equal 1, run.coordinator.snapshot["attempts"].values.count { |row| row["node"] == "VERIFY" }
  end

  def test_red_build_asked_about_itself_is_not_asked_again_once_answered
    runner = read_runner_for_red_build_asked_about
    run, question = assert_text_for_red_build_asked_about(runner)
    verify_answers_assert_question(run: run, question: question, runner: runner)
  end

  private def read_runner_for_red_build_asked_about
    data = script
    data["audit"] = [unmet_audit(data), data["audit"][0]]
    data["review"] *= 2
    data["build"] += [{"output" => {"questions" => ["Can someone run the browser suite?"]}}, {"output" => {"questions" => [], "summary" => "Nothing to change"}}]
    runner = Giraffe::Runners::Scripted.new(data)
  end

  private def assert_text_for_red_build_asked_about(runner)
    run = start
    execute(run, data: runner)
    question = run.state["questions"].first
    assert_equal "Can someone run the browser suite?", question["text"]
    [run, question]
  end

  private def verify_answers_assert_question(run:, question:, runner:)
    run.answer(question["id"], text: "It passed on this candidate")
    execute(run, data: runner)
    assert_equal "draft_pr", run.state["status"]
  end
end

class HarnessVerifyRecurrenceTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_same_verify_cause_without_human_answer_reaches_recurrence_stop
    run, error = verify_recurrence_assert_error
    stop_id = verify_recurrence_assert_failure_queue(error: error, run: run)
    assert_kind(run: run, stop_id: stop_id)
  end

  private def verify_recurrence_assert_error
    data = distinct_edits_script(4)
    runner = Giraffe::Runners::Scripted.new(data)
    run = start
    error = assert_raises(PrGraph::Coordinator::CoordinatorError) { execute(run, data: runner) }
    [run, error]
  end

  private def verify_recurrence_assert_failure_queue(error:, run:)
    assert_match(/recurring failure.*verification:ac_audit:.*found unmet criteria/, error.message)
    assert_equal "paused", run.state["status"]
    snapshot = run.coordinator.snapshot
    assert snapshot.dig("failure_queue", "stopped")
    stop_id = snapshot.dig("failure_queue", "active_stops").first.fetch("stop_id")
  end

  private def assert_kind(run:, stop_id:)
    question = run.state["questions"].first
    assert_equal stop_id, question["id"]
    assert_equal "recurrence_stop", question["kind"]
    assert_empty github.calls
  end

  def test_distinct_verify_causes_do_not_add_up_to_a_recurrence_stop
    data, bad, other_class = read_bad
    unmet_other_clause = read_unmet_other_clause(data)
    run = verify_recurrence_start_bug_run(data: data, unmet_other_clause: unmet_other_clause, bad: bad, other_class: other_class)
    queue = assert_stopped(run: run, data: data)
    verify_recurrence_assert_failure_id(queue)
  end

  private def read_bad
    data = copy(bug_script)
    bad = copy(data["spec_audit"][0]).tap { |row| row["specs"][0]["classes"] = ["restates_literal"] }
    other_class = copy(data["spec_audit"][0]).tap { |row| row["specs"][0]["classes"] = ["mocks_subject"] }
    [data, bad, other_class]
  end

  private def read_unmet_other_clause(data)
    unmet_other_clause = copy(data["audit"][0]).tap { |row| row["clauses"][1] = {"clause_id" => clauses[1], "verdict" => "unmet", "reason" => "Input is absent"} }
    data["build"] += (1..4).map do |n|
      {"output" => {"questions" => [], "summary" => "Fix #{n}"}, "writes" => {"test/greeting_test.rb" => %(# try #{n}\n) + data["build"][0]["writes"]["test/greeting_test.rb"]}}
    end
    unmet_other_clause
  end

  private def verify_recurrence_start_bug_run(data:, unmet_other_clause:, bad:, other_class:)
    data["review"] *= 5
    data["audit"] = [data["audit"][0], data["audit"][0], unmet_audit(data), unmet_other_clause, data["audit"][0]]
    data["spec_audit"] = [bad, other_class] + ([data["spec_audit"][0]] * 3)
    run = start_bug
  end

  private def assert_stopped(run:, data:)
    execute(run, data: data)
    assert_equal "draft_pr", run.state["status"]
    queue = run.coordinator.snapshot.fetch("failure_queue")
    refute queue["stopped"]
    queue
  end

  private def verify_recurrence_assert_failure_id(queue)
    assert_empty queue["stops"]
    assert_equal 4, queue["findings"].map { |finding| finding["failure_id"] }.uniq.length
  end

  def test_verify_failure_identity_stabilizes_noise_and_distinguishes_causes
    klass, base = assert_klass
    spec_pass = assert_spec_pass(base: base, klass: klass)
    screen_a = assert_screen_a(klass: klass, spec_pass: spec_pass)
    assert_klass_for_verify_failure_identity_stabilizes(klass: klass, screen_a: screen_a)
  end

  private def assert_klass
    klass = Giraffe::Steps::Verify::FailureIdentity
    base = klass.for("reason" => "spec /tmp/giraffe-proof-111/tree/spec.rb fails from a clean checkout with no mutation applied (exit 1): 0x1a sha #{'a' * 40} #{'11111111-1111-4111-8111-111111111111'} 0.25s --seed 12")
    same = klass.for("reason" => "spec /tmp/giraffe-proof-222/tree/spec.rb fails from a clean checkout with no mutation applied (exit 1): 0x2b sha #{'b' * 40} #{'22222222-2222-4222-8222-222222222222'} 1.40s --seed 99")
    assert_equal base, same
    [klass, base]
  end

  private def assert_spec_pass(base:, klass:)
    assert_match PrGraph::FailureLog::ID, base
    check_a = klass.for("reason" => "Executable verification failed", "checks" => [{"command" => ["test"], "exit_code" => 1, "excerpt" => "Failure in test_alpha"}])
    check_b = klass.for("reason" => "Executable verification failed", "checks" => [{"command" => ["test"], "exit_code" => 1, "excerpt" => "Failure in test_beta"}])
    refute_equal check_a, check_b
    spec_pass = klass.for("reason" => "spec_audit flagged", "spec_audit" => {"specs" => [{"ref" => "a_test.rb:4", "classes" => [], "mutation" => {"result" => "pass"}}]})
  end

  private def assert_screen_a(klass:, spec_pass:)
    spec_same = klass.for("reason" => "spec_audit flagged", "spec_audit" => {"specs" => [{"ref" => "a_test.rb:4", "classes" => ["passes_without_change"], "mutation" => {"result" => "pass"}}]})
    spec_diff = klass.for("reason" => "spec_audit flagged", "spec_audit" => {"specs" => [{"ref" => "a_test.rb:9", "classes" => ["mocks_subject"], "mutation" => {"result" => "fail"}}]})
    assert_equal spec_pass, spec_same
    refute_equal spec_pass, spec_diff
    screen_a = klass.for("reason" => "Screens look broken: hud.png: cut off", "screens" => [{"name" => "hud.png", "verdict" => "broken", "note" => "text cut"}])
  end

  private def assert_klass_for_verify_failure_identity_stabilizes(klass:, screen_a:)
    screen_b = klass.for("reason" => "Screens look broken: menu.png: cut off", "screens" => [{"name" => "menu.png", "verdict" => "broken", "note" => "text cut"}])
    refute_equal screen_a, screen_b
  end
end

class HarnessVerifyRecurrenceRestartTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_human_answer_resets_recurrence_count
    runner, run = read_runner_for_human_answer_resets_recurrence_2
    4.times do
      verify_recurrence_restart_assert_runner(run: run, runner: runner)
    end
    assert_runner_for_human_answer_resets_recurrence(run: run, runner: runner)
  end

  private def verify_recurrence_restart_assert_runner(run:, runner:)
    execute(run, data: runner)
    assert_equal "waiting_for_answers", run.state["status"]
    run.answer(run.state["questions"].first["id"], text: "Please keep verifying")
  end

  private def read_runner_for_human_answer_resets_recurrence_2
    runner = read_runner_for_human_answer_resets_recurrence
    run = start
    [runner, run]
  end

  private def assert_runner_for_human_answer_resets_recurrence(run:, runner:)
    coverage = assert_failure_queue_for_human_answer_resets_recurrence(run: run, runner: runner)
    batch_data = assert_node_for_human_answer_resets_recurrence(coverage)
    batch_runner, second_run = read_batch_runner(batch_data)
    assert_failure_queue_with_waiting_for_answers(second_run: second_run, batch_runner: batch_runner)
    assert_failure_queue_with_processed(second_run: second_run, batch_runner: batch_runner)
  end

  private def read_runner_for_human_answer_resets_recurrence
    data = script
    data["audit"] = ([unmet_audit(data)] * 4) + [data["audit"][0]]
    data["review"] *= 5
    data["build"] += Array.new(4) { {"output" => {"questions" => [], "summary" => "Nothing to change"}} }
    runner = Giraffe::Runners::Scripted.new(data)
  end

  private def assert_failure_queue_for_human_answer_resets_recurrence(run:, runner:)
    execute(run, data: runner)
    assert_equal "draft_pr", run.state["status"]
    snapshot = run.coordinator.snapshot
    refute snapshot.dig("failure_queue", "stopped")
    coverage = snapshot.fetch("outcome_coverage")
  end

  private def assert_node_for_human_answer_resets_recurrence(coverage)
    builds = coverage.fetch("history").select { |row| row["node"] == "BUILD" }
    statuses = builds.map { |row| row.fetch("clauses").map { |clause| clause.fetch("status") }.uniq }
    assert_equal [["advanced"]] + [["unchanged"]] * 4, statuses
    assert_includes coverage.dig("clauses", clauses.first, "supports").map { |row| row.fetch("node") }, "BUILD"

    batch_data = distinct_edits_script(6)
  end

  private def read_batch_runner(batch_data)
    batch_data["build"][3] = {"output" => {"questions" => ["Need direction on clause 1"]}}
    batch_data["build"].insert(4, edit("Attempt 3 after answer", content: "puts 'fixed after answer 1'\n"))
    batch_runner = Giraffe::Runners::Scripted.new(batch_data)
    second_run = start(max_build_attempts: 10)
    [batch_runner, second_run]
  end

  private def assert_failure_queue_with_waiting_for_answers(second_run:, batch_runner:)
    execute(second_run, data: batch_runner)
    assert_equal "waiting_for_answers", second_run.state["status"]
    assert_equal 2, second_run.coordinator.snapshot.dig("failure_queue", "processed").length
    second_run.answer(second_run.state["questions"].first["id"], text: "Try adjusting clause 1 wording")
    assert_equal 2, second_run.coordinator.snapshot.dig("failure_queue", "cleared_batch_ids").length
  end

  private def assert_failure_queue_with_processed(second_run:, batch_runner:)
    error = assert_raises(PrGraph::Coordinator::CoordinatorError) { execute(second_run, data: batch_runner) }
    assert_match(/recurring failure/, error.message)
    assert_equal 5, second_run.coordinator.snapshot.dig("failure_queue", "processed").length
  end
end

class HarnessCliVerifyRecurrenceTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_cli_answer_lifts_recurrence_stop_durably_and_second_stop_tracks_only_active_stop
    db_path, cfg, run = read_db_path
    runner, stop_id, queue = assert_runner_for_cli_answer_lifts_recurrence(run: run, cfg: cfg)
    restored = assert_cleared_batch_ids(queue: queue, stop_id: stop_id, run: run, db_path: db_path)
    assert_restored(restored: restored, queue: queue, run: run, runner: runner)
  end

  private def assert_runner_for_cli_answer_lifts_recurrence(run:, cfg:)
    runner = read_runner_for_cli_answer_lifts_recurrence
    stop_id, commands = assert_stop_id(run: run, runner: runner, cfg: cfg)

    assert_stop_id_for_cli_answer_lifts_recurrence(run: run, stop_id: stop_id)
    queue = assert_questions(run: run, commands: commands)
    [runner, stop_id, queue]
  end

  private def assert_restored(restored:, queue:, run:, runner:)
    assert_resumes(restored: restored, queue: queue, run: run, runner: runner)
    bare_run, bare_runner = assert_bare_run(runner)
    first_stop = assert_first_stop(bare_run: bare_run, bare_runner: bare_runner)
    after_second = assert_failure_queue_for_cli_answer_lifts_recurrence(bare_run: bare_run, bare_runner: bare_runner)
    assert_stop_id_with_stops(after_second: after_second, first_stop: first_stop)
  end

  private def read_db_path
    require_relative "../lib/giraffe/control"
    db_path = sqlite_path
    cfg = config(store: "mirrored", backend: "sqlite", database: db_path)
    run = Giraffe::Run.start(cfg, ticket: ticket)
    [db_path, cfg, run]
  end

  private def read_runner_for_cli_answer_lifts_recurrence
    data = distinct_edits_script(8)
    green_audit = copy(script["audit"][0])
    data["audit"] = ([unmet_audit(data)] * 4) + [green_audit]
    runner = Giraffe::Runners::Scripted.new(data)
  end

  private def assert_stop_id(run:, runner:, cfg:)
    assert_raises(PrGraph::Coordinator::CoordinatorError) { execute(run, data: runner) }

    stop_id = cli("status", run.path).dig("questions", 0, "id")
    commands = Giraffe::Control::RunCommands.new(cfg)
    assert_equal %w[sync cancel answer], commands.available(run.reload!, snapshot: Giraffe::GraphView.new(run).snapshot)
    [stop_id, commands]
  end

  private def assert_stop_id_for_cli_answer_lifts_recurrence(run:, stop_id:)
    failures_file = Giraffe::LocalStore.sibling(run.path, ".failures.jsonl")
    before_failures = File.binread(failures_file)
    assert_raises(Giraffe::UnstorableContent) { run.answer(stop_id, text: "ghp_#{'a' * 36}") }
    assert_equal before_failures, File.binread(failures_file)

    cli("answer", run.path, stop_id, "Verify the greeting directly against app.rb")
  end

  private def assert_questions(run:, commands:)
    run.reload!
    assert_nil run.state["error"]
    assert_empty run.state["questions"]
    assert_equal %w[sync cancel resume], commands.available(run, snapshot: Giraffe::GraphView.new(run).snapshot)
    queue = Giraffe::Run.load(run.path).coordinator.snapshot.fetch("failure_queue")
  end

  private def assert_cleared_batch_ids(queue:, stop_id:, run:, db_path:)
    refute queue["stopped"]
    assert_empty queue["active_stops"]
    assert_equal [stop_id], queue["resumes"].first.fetch("lifted_stop_ids")
    assert_equal 3, queue["cleared_batch_ids"].length

    restored = cli("restore", run.id, "--database", db_path, "--ticket", ticket["id"], "--destination", File.join(tmp, "restored-lift"))
  end

  private def assert_resumes(restored:, queue:, run:, runner:)
    restored_queue = Giraffe::Run.load(restored["path"]).coordinator.snapshot.fetch("failure_queue")
    refute restored_queue["stopped"]
    assert_equal queue["resumes"], restored_queue["resumes"]

    execute(run, data: runner)
    assert_equal "draft_pr", run.state["status"]
  end

  private def assert_bare_run(runner)
    build_prompts = runner.calls.select { |call| call[:step] == "build" }.map { |call| call[:prompt] }
    assert_includes build_prompts.last, "Verify the greeting directly against app.rb"

    # Answering by raw stop_id also lifts a stop when state["questions"] is empty and allows a later independent stop.
    bare_run = start(max_build_attempts: 10)
    bare_runner = Giraffe::Runners::Scripted.new(distinct_edits_script(8))
    [bare_run, bare_runner]
  end

  private def assert_first_stop(bare_run:, bare_runner:)
    assert_raises(PrGraph::Coordinator::CoordinatorError) { execute(bare_run, data: bare_runner) }
    first_stop = bare_run.coordinator.snapshot.dig("failure_queue", "active_stops").first.fetch("stop_id")
    bare_run.update(questions: [])
    bare_run.answer(first_stop, text: "Try a different fix")
    first_stop
  end

  private def assert_failure_queue_for_cli_answer_lifts_recurrence(bare_run:, bare_runner:)
    refute bare_run.coordinator.snapshot.dig("failure_queue", "stopped")
    second_error = assert_raises(PrGraph::Coordinator::CoordinatorError) { execute(bare_run, data: bare_runner) }
    assert_match(/recurring failure/, second_error.message)
    after_second = bare_run.coordinator.snapshot.fetch("failure_queue")
  end

  private def assert_stop_id_with_stops(after_second:, first_stop:)
    assert_equal 2, after_second["stops"].length
    assert_equal 1, after_second["active_stops"].length
    refute_equal first_stop, after_second["active_stops"].first.fetch("stop_id")
  end
end

class HarnessNarrowViewportTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  # The cut-down HUD of the first version of CHUNKY-22, in real Chrome through the real macOS sandbox. Every gate
  # passed it. A person found it in a screenshot, and its fix, 81d2a72, measures what this fixture does.
  def test_the_line_that_ran_off_a_phone_at_695756d_cannot_reach_a_draft
    fixture, data = read_fixture
    run = narrow_viewport_start_run(data: data, fixture: fixture)
    stopped = narrow_viewport_assert_failures(run: run, data: data)
    narrow_viewport_assert_excerpt(stopped: stopped, run: run)
    narrow_viewport_assert_path(stopped: stopped, run: run)
  end

  private def read_fixture
    skip "no Chrome here to draw with" unless ScreenFit.chrome
    fixture = ->(name) { File.read(File.join(ROOT, "tests/fixtures/screens", name), encoding: "UTF-8") }
    data = script
    data["build"][0]["writes"].merge!("hud.html" => fixture["hud_695756d.html"], "fit_check.rb" => fixture["fit_check.rb"])
    [fixture, data]
  end

  private def narrow_viewport_start_run(data:, fixture:)
    data["build"] << {"output" => {"questions" => [], "summary" => "Two short rows"}, "writes" => {"hud.html" => fixture["hud_81d2a72.html"]}}
    data["review"] *= 2
    data["audit"] = [ruled(looks_fine("hud-320.png"), looks_fine("hud-390.png"))]
    check = [RbConfig.ruby, "fit_check.rb", "hud.html", "{shots}"]
    run = start(screen_checks: [check], sandbox_checks: RbConfig::CONFIG["host_os"].include?("darwin"))
  end

  private def narrow_viewport_assert_failures(run:, data:)
    execute(run, data: data)
    verifications = run.coordinator.snapshot["artifacts"].select { |row| row["family"] == "verification" }
    stopped = JSON.parse(File.read(File.join(run.directory, verifications.first["content_ref"])))
    assert_equal 1, stopped["failures"]
    stopped
  end

  private def narrow_viewport_assert_excerpt(stopped:, run:)
    assert_equal 1, stopped["checks"].last["exit_code"]
    assert_match(/FAIL at 320 wide: "Hood up .* 100%" ends at \d+/, stopped["checks"].last["excerpt"])
    assert_match(/FAIL at 320 wide/, calls_to("build").last[:prompt], "BUILD hears where the line ended")
    assert_equal 1, calls_to("audit").length, "nothing is paid to audit a screen that does not fit"
    assert_equal "draft_pr", run.state["status"]
  end

  private def narrow_viewport_assert_path(stopped:, run:)
    refute_equal stopped["candidate_sha"], run.coordinator.snapshot["published"]["candidate_sha"]
    assert_equal %w[hud-320.png hud-390.png], verification_of(run)["screenshots"].map { |shot| shot["name"] }
    assert_equal "\x89PNG".b, File.binread(verification_of(run)["screenshots"].first["path"], 4), "they are real pictures"
  end
end

class HarnessScreenChecksTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_a_failing_screen_check_goes_red_before_an_audit_is_paid_for
    data, fits_once_fixed = read_fits_once_fixed
    assert_fits_once_fixed(fits_once_fixed: fits_once_fixed, data: data)
    assert_equal 1, github.calls.length
  end

  private def read_fits_once_fixed
    data = script
    data["build"] << edit("Made it fit", content: "puts 'fixed again'\n")
    data["review"] *= 2
    fits_once_fixed = [RbConfig.ruby, "-e", "abort 'it ends at 467 of 390' unless File.read('app.rb').include?('again')"]
    [data, fits_once_fixed]
  end

  private def assert_fits_once_fixed(fits_once_fixed:, data:)
    run = start(screen_checks: [fits_once_fixed])
    execute(run, data: data)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 1, calls_to("audit").length
    assert_includes calls_to("build").last[:prompt], "it ends at 467 of 390"
  end

  def test_what_a_screen_check_draws_is_kept_and_the_auditor_must_rule_on_each_picture
    run, shots = assert_shots
    assert_path_for_what_screen_check_draws(shots)
    assert_screens(run: run, shots: shots)
  end

  private def assert_shots
    data = script
    data["audit"] = [ruled(looks_fine("a.png"), looks_fine("b.png"))]
    run = assert_resume_asks_again("audit", data: data, refusal: RefusedResponse.new(output: ruled(looks_fine("a.png")), reason: /b\.png/), screen_checks: [draws("a.png", "b.png")], store: "mirrored")
    shots = verification_of(run)["screenshots"]
    [run, shots]
  end

  private def assert_path_for_what_screen_check_draws(shots)
    assert_equal %w[a.png b.png], shots.map { |shot| shot["name"] }
    assert_equal "picture of b.png", File.read(shots.last["path"])
    assert_equal Digest::SHA256.hexdigest("picture of b.png"), shots.last["sha256"]
    assert_includes calls_to("audit").last[:prompt], shots.last["path"]
    assert_includes calls_to("plan").first[:prompt], "{shots}", "PLAN knows what will look at the screen"
  end

  private def assert_screens(run:, shots:)
    assert_equal "{shots}", verification_of(run)["checks"].last["command"].last, "recorded as declared, not with a directory that is gone"
    assert_empty git.call(File.join(run.directory, "worktree"), "status", "--porcelain"), "they drew in a checkout of their own"
    assert_equal [%w[a.png fits], %w[b.png fits]], verification_of(run)["screens"].map { |row| row.values_at("name", "verdict") }
    assert_includes File.read(ENV["FAKE_TEMPER_CONTEXT"]), shots.last["sha256"], "the store knows which picture was ruled on"
    refute_includes File.read(ENV["FAKE_TEMPER_CONTEXT"]), "picture of b.png", "but the picture stays on this host"
  end

  def test_a_link_a_candidate_planted_is_not_kept_as_a_picture
    plants, data = read_plants
    assert_name(data: data, plants: plants)
  end

  private def read_plants
    private_file = File.join(tmp, "private.png")
    File.write(private_file, "not for anyone")
    plants = [RbConfig.ruby, "-e", "File.symlink(#{private_file.inspect}, File.join(ARGV[0], 'planted.png')); File.write(File.join(ARGV[0], 'real.png'), 'pixels')", "{shots}"]
    data = script
    [plants, data]
  end

  private def assert_name(data:, plants:)
    data["audit"] = [ruled(looks_fine("real.png"))]
    run = start(screen_checks: [plants])
    execute(run, data: data)
    assert_equal %w[real.png], verification_of(run)["screenshots"].map { |shot| shot["name"] }
  end

  def test_a_screen_ruled_broken_stops_the_draft_and_asks_a_person_to_look_at_that_picture
    runner = read_runner_for_screen_ruled_broken_stops
    run = screen_checks_assert_runner(runner)
    picture, question = assert_picture(run)
    assert_text_for_screen_ruled_broken_stops(question: question, picture: picture, run: run, runner: runner)
    assert_includes calls_to("audit").last[:prompt], "known leftover"
  end

  private def read_runner_for_screen_ruled_broken_stops
    data = script
    data["audit"] = [ruled(looks_broken("hood.png", note: "The line runs off the right edge")), ruled(looks_fine("hood.png"))]
    data["review"] *= 2
    data["build"] << {"output" => {"questions" => [], "summary" => "Nothing to change"}}
    runner = Giraffe::Runners::Scripted.new(data)
  end

  private def screen_checks_assert_runner(runner)
    run = start(screen_checks: [draws("hood.png")])
    execute(run, data: runner)
    assert_equal "waiting_for_answers", run.state["status"]
    assert_empty github.calls
    run
  end

  private def assert_picture(run)
    picture = verification_of(run)["screenshots"].first["path"]
    assert_includes calls_to("build").last[:prompt], "The line runs off the right edge"
    assert_includes calls_to("build").last[:prompt], picture
    question = run.state["questions"].first
    [picture, question]
  end

  private def assert_text_for_screen_ruled_broken_stops(question:, picture:, run:, runner:)
    assert_includes question["text"], "The line runs off the right edge"
    assert_includes question["text"], picture
    run.answer(question["id"], text: "That is a known leftover, fine for this ticket")
    execute(run, data: runner)
    assert_equal "draft_pr", run.state["status"]
  end
end

class HarnessScreenReviewTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_a_ui_ticket_whose_screen_checks_drew_nothing_goes_red
    data = prepare_ui_ticket_whose
    run = start_run_for_ui_ticket_whose_screen(data)
    assert_node_for_ui_ticket_whose_screen(run)
  end

  private def prepare_ui_ticket_whose
    data = script
    data["plan"][0]["ui"] = true
    data["build"] << edit("Took a screenshot of it", content: "puts 'fixed again'\n")
    data["review"] *= 2
    data
  end

  private def start_run_for_ui_ticket_whose_screen(data)
    data["audit"] = [ruled(looks_fine("a.png"))]
    draws_once_fixed = [RbConfig.ruby, "-e", "File.write(File.join(ARGV[0], 'a.png'), 'pixels') if File.read('app.rb').include?('again')", "{shots}"]
    run = start(screen_checks: [draws_once_fixed])
    execute(run, data: data)
    run
  end

  private def assert_node_for_ui_ticket_whose_screen(run)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 2, run.coordinator.snapshot["attempts"].values.count { |attempt| attempt["node"] == "BUILD" }
    assert_match(/no screenshot/, calls_to("build").last[:prompt])
    assert_equal 1, calls_to("audit").length
  end

  # Triage's flag alone: PLAN saying otherwise does not make the screen visible to anything.
  def test_a_ui_ticket_nothing_can_see_asks_a_person_to_look_at_each_candidate
    runner, run = assert_runner_for_ui_ticket_nothing_can_2
    assert_runner_for_ui_ticket_nothing_can_3(run: run, runner: runner)
  end

  private def assert_runner_for_ui_ticket_nothing_can_2
    data, broken = read_broken
    runner = read_runner_for_ui_ticket_nothing_can(data: data, broken: broken)
    run = assert_runner_for_ui_ticket_nothing_can(runner)
    [runner, run]
  end

  private def assert_runner_for_ui_ticket_nothing_can_3(run:, runner:)
    first, worktree = assert_text_for_ui_ticket_nothing_can(run)
    second = screen_review_assert_second(run: run, runner: runner)
    assert_text_for_ui_ticket_nothing_can_2(second: second, worktree: worktree, first: first, run: run)
    assert_runner_with_draft_pr(run: run, runner: runner)
  end

  private def read_broken
    data = script
    data["triage"][0]["ui"] = true
    broken = copy(data["audit"][0])
    broken["clauses"][0] = {"clause_id" => clauses[0], "verdict" => "unmet", "reason" => "A person saw it run off the screen"}
    [data, broken]
  end

  private def read_runner_for_ui_ticket_nothing_can(data:, broken:)
    data["audit"] = [broken, data["audit"][0]]
    data["build"] << edit("Made it fit", content: "puts 'fixed again'\n")
    data["review"] *= 2
    runner = Giraffe::Runners::Scripted.new(data)
  end

  private def assert_runner_for_ui_ticket_nothing_can(runner)
    run = start
    execute(run, data: runner)
    assert_equal "waiting_for_answers", run.state["status"]
    assert_empty calls_to("audit"), "a person looks before an audit is paid for"
    run
  end

  private def assert_text_for_ui_ticket_nothing_can(run)
    first = run.state["questions"].first
    worktree = File.join(run.directory, "worktree")
    assert_includes first["text"], git.head(worktree)
    run.answer(first["id"], text: "It runs off the right edge at 390 wide")
    [first, worktree]
  end

  private def screen_review_assert_second(run:, runner:)
    execute(run, data: runner)
    assert_includes calls_to("audit").first[:prompt], "runs off the right edge"
    assert_equal "waiting_for_answers", run.state["status"]
    second = run.state["questions"].first
  end

  private def assert_text_for_ui_ticket_nothing_can_2(second:, worktree:, first:, run:)
    assert_includes second["text"], git.head(worktree), "what was seen on one candidate says nothing about the next"
    refute_equal first["id"], second["id"]
    run.answer(second["id"], text: "All of it is on the screen now")
  end

  private def assert_runner_with_draft_pr(run:, runner:)
    execute(run, data: runner)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 1, github.calls.length
  end
end

class HarnessScreenSandboxTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  # With the network open, what a screen check can read can leave.
  def test_a_screen_check_gets_the_network_and_little_of_the_home_directory
    home = screen_sandbox_read_home
    outside = File.join(Etc.getpwuid.dir, ".giraffe-sandbox-probe-#{Process.pid}")
    with_screen_server(home) { |connects| screen_sandbox_assert_home(home: home, connects: connects, outside: outside) }
  ensure
    FileUtils.rm_f(outside) if outside
  end



  private def screen_sandbox_assert_home(home:, connects:, outside:)
    reads = ->(path) { [RbConfig.ruby, "-e", "File.read(#{File.join(home, path).inspect})"] }
    writes_outside = [RbConfig.ruby, "-e", "File.write(#{outside.inspect}, 'x')"]
    plain, open = assert_plain(connects)
    assert_plain_for_screen_check_gets_network(plain: plain, reads: reads, open: open, connects: connects)
    assert_open(open: open, reads: reads, writes_outside: writes_outside, outside: outside)
  end

  private def screen_sandbox_read_home
    skip "the sandbox is macOS only" unless RbConfig::CONFIG["host_os"].include?("darwin")
    home = File.join(File.realpath(tmp), "home")
    FileUtils.mkdir_p(%w[.ssh tool/bin tool/lib].map { |path| File.join(home, path) })
    {".ssh/id" => "private", "notes.txt" => "private", "tool/lib/runtime" => "a tool's own file", "tool/credentials.toml" => "private", ".gitconfig" => "[user]\n"}.each { |path, text| File.write(File.join(home, path), text) }
    home
  end

  private def with_screen_server(home)
    ENV["HOME"] = home
    ENV["PATH"] = "#{File.join(home, 'tool/bin')}:#{ENV.fetch('PATH')}"
    TCPServer.open("127.0.0.1", 0) do |server|
      yield [RbConfig.ruby, "-rsocket", "-e", "TCPSocket.new('127.0.0.1', #{server.addr[1]})"]
    end
  end



  private def assert_plain(connects)
    checks = Giraffe::Checks.new(config(sandbox_checks: true), command: command)
    plain = ->(command) { checks.run(repo, commands: [command]).first["exit_code"] }
    open = ->(command) { checks.run(repo, commands: [command], network: true).first["exit_code"] }

    refute_equal 0, plain[connects], "an ordinary check stays off the network"
    [plain, open]
  end

  private def assert_plain_for_screen_check_gets_network(plain:, reads:, open:, connects:)
    assert_equal 0, plain[reads["notes.txt"]], "and reads as it always has"
    refute_equal 0, plain[reads[".ssh/id"]]

    assert_equal 0, open[connects]
    refute_equal 0, open[reads["notes.txt"]]
    refute_equal 0, open[reads[".ssh/id"]]
  end

  private def assert_open(open:, reads:, writes_outside:, outside:)
    assert_equal 0, open[reads["tool/lib/runtime"]], "the libraries beside a tool on its PATH stay readable"
    refute_equal 0, open[reads["tool/credentials.toml"]], "and nothing else beside it does"
    assert_equal 0, open[reads[".gitconfig"]], "git dies without it"
    refute_equal 0, open[writes_outside]
    refute File.exist?(outside)
  end
end

class HarnessSandboxPathsTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  # A process asks the keychain's services for a token, so no file rule covers it. No password is read here: there is
  # no such item. A search the services refuse says it was not valid, and one they answer only that nothing was found.
  def test_no_check_can_reach_the_keychain
    asks, checks = assert_stderr
    assert_excerpt_for_no_check_can_reach(checks: checks, asks: asks)
  end

  private def assert_stderr
    skip "the sandbox is macOS only" unless RbConfig::CONFIG["host_os"].include?("darwin")
    asks = ["/usr/bin/security", "find-generic-password", "-s", "giraffe-test-no-such-item"]
    checks = Giraffe::Checks.new(config(sandbox_checks: true), command: command)
    refute_match(/not valid/, command.capture(asks, cwd: repo)["stderr"], "outside the sandbox the keychain answers")
    [asks, checks]
  end

  private def assert_excerpt_for_no_check_can_reach(checks:, asks:)
    assert_match(/not valid/, checks.run(repo, commands: [asks]).first["excerpt"])
    assert_match(/not valid/, checks.run(repo, commands: [asks], network: true).first["excerpt"])
  end

  # BSD mktemp -d writes into the per-user temporary directory whatever TMPDIR says, so the sandbox must allow it.
  def test_mktemp_works_in_the_sandbox_when_tmpdir_points_elsewhere
    darwin = File.realpath(darwin_temp_directory)
    with_custom_tmpdir { assert_per_user_temp_file(darwin) }
  end

  def test_the_real_profile_makes_the_per_user_temporary_directory_writable
    raw = darwin_temp_directory
    with_custom_tmpdir { assert_user_temp_profile(raw) }
  end

  private def darwin_temp_directory
    skip "the sandbox is macOS only" unless RbConfig::CONFIG["host_os"].include?("darwin")
    raw = Etc.confstr(65537)
    skip "no per-user temporary directory" unless raw && File.directory?(raw)
    raw
  end

  private def with_custom_tmpdir(&probe)
    Dir.mktmpdir("giraffe-custom-tmp-", "/tmp") { |path| with_tmpdir(path, &probe) }
  end

  private def with_tmpdir(path)
    old = ENV["TMPDIR"]
    ENV["TMPDIR"] = path
    yield
  ensure
    ENV["TMPDIR"] = old
  end

  private def assert_per_user_temp_file(darwin)
    result = Giraffe::Checks.new(config(sandbox_checks: true), command: command).run(repo, commands: [%w[/usr/bin/mktemp -d]]).first
    assert_equal 0, result["exit_code"], result.inspect
    assert_temp_location(result, darwin: darwin)
  end

  private def assert_temp_location(result, darwin:)
    created = result["excerpt"].to_s[%r{/\S+}].to_s
    assert File.realpath(created).start_with?("#{darwin}/"), "#{created} is not under #{darwin}"
  ensure
    FileUtils.rm_rf(created) if created && !created.empty?
  end

  private def assert_user_temp_profile(raw)
    argv = Giraffe::Sandbox::Seatbelt.new.wrap(%w[/usr/bin/mktemp -d], cwd: repo)
    assert_includes argv.join("\n"), File.realpath(raw).inspect
  end
end

class HarnessLegacyScreenConfigTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_a_run_started_before_screen_checks_existed_still_runs
    old = Giraffe::Config.new(config.data.reject { |key, _| key == "screen_checks" }, resolved: true)
    run = Giraffe::Run.start(old, ticket: ticket)
    execute(run)
    assert_equal "draft_pr", run.state["status"]
  end
end

class HarnessVerifyRebuildTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_verify_red_edge_is_rebuilt_and_old_evidence_is_invalidated
    run, snapshot, verification = assert_snapshot_for_verify_red_edge_rebuilt
    verify_rebuild_assert_artifacts(verification: verification, snapshot: snapshot, run: run)
  end

  private def assert_snapshot_for_verify_red_edge_rebuilt
    data = prepare_verify_red_edge
    prepare_verify_red_edge_for_verify_red_edge_rebuilt(data)
    run = assert_verify_red_edge(data)
    snapshot, verification = assert_edges(run)
    [run, snapshot, verification]
  end

  private def verify_rebuild_assert_artifacts(verification:, snapshot:, run:)
    observed, verify = assert_failure_queue_for_verify_red_edge_rebuilt(verification: verification, snapshot: snapshot, run: run)
    failed, passed, edge = read_failed(verify: verify, observed: observed)
    verify_rebuild_assert_snapshot(snapshot: snapshot, failed: failed, edge: edge, passed: passed)
    assert_equal [failed["attempt_id"], passed["attempt_id"]].sort, verify["artifacts"].map { |row| row["attempt_id"] }.sort
  end

  private def prepare_verify_red_edge
    data = script
    first = Marshal.load(Marshal.dump(data["audit"][0]))
    first["clauses"][0] = {"clause_id" => clauses[0], "verdict" => "unmet", "reason" => "Greeting needs another adjustment"}
    data["audit"].unshift(first)
    data
  end

  private def prepare_verify_red_edge_for_verify_red_edge_rebuilt(data)
    units = data["plan"][0]["implementation_plan"]["steps"]
    units << units[0].merge("id" => "second")
    data["build"] << {"output" => {"questions" => [], "summary" => "Nothing further for this unit"}}
    data["build"] << {"output" => {"questions" => [], "summary" => "Addressed acceptance finding"}, "writes" => {"app.rb" => "puts 'fixed again'\n"}}
    data["review"] << data["review"][0]
  end

  private def assert_verify_red_edge(data)
    run = start
    execute(run, data: data)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 3, runner.calls.count { |call| call[:step] == "build" }, "a red edge is one fix batch, not a replay of every unit"
    run
  end

  private def assert_edges(run)
    snapshot = run.coordinator.snapshot
    assert_equal 2, snapshot["attempts"].values.count { |a| a["node"] == "BUILD" }
    assert_equal 1, snapshot["edges"].length
    verification = snapshot["artifacts"].select { |a| a["family"] == "verification" }
    [snapshot, verification]
  end

  private def assert_failure_queue_for_verify_red_edge_rebuilt(verification:, snapshot:, run:)
    assert_equal %w[current invalidated], verification.map { |a| a["status"] }.sort
    assert_empty snapshot.dig("failure_queue", "pending")
    observed = read_run(run.config["runs_dir"], id: run.id)
    verify = observed.fetch("nodes").find { |node| node["id"] == "VERIFY" }
    [observed, verify]
  end

  private def read_failed(verify:, observed:)
    failed, passed = verify.fetch("attempts")
    edge = observed.fetch("events").find { |event| event["e"] == "edge" && event["from"] == "VERIFY" }
    [failed, passed, edge]
  end

  private def verify_rebuild_assert_snapshot(snapshot:, failed:, edge:, passed:)
    raw = snapshot.fetch("edges").first
    assert_match(/ac_audit found unmet criteria/, failed.fetch("reason"))
    assert_equal raw.values_at("reason", "finding_id"), edge.values_at("reason", "finding_id")
    assert_equal failed.values_at("attempt_id", "reason", "finding_id"), edge.values_at("from_attempt_id", "reason", "finding_id")
    refute passed.key?("reason")
  end
end

class HarnessScreenSkipOnNonViewDiffTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_screen_checks_constructor_keywords_remain_unchanged
    params = Giraffe::ScreenChecks.instance_method(:initialize).parameters
    assert_equal [[:keyreq, :git], [:keyreq, :checks], [:keyreq, :worktree], [:keyreq, :commands]], params
  end

  def test_verify_skips_rerunning_screen_checks_on_test_only_diff_after_prior_pass
    counter = File.join(tmp, "screen_runs.log")
    run = start(screen_checks: [counting_screen_check(counter)], spec_command: [RbConfig.ruby, "{spec}"])
    execute(run, data: test_only_rebuild_script)
    assert_reused_screen_check(run, counter: counter)
  end

  def test_verify_skips_rerunning_screen_checks_on_backend_only_diff_after_prior_pass
    counter = File.join(tmp, "screen_backend_runs.log")
    data = test_only_rebuild_script.tap { |d| d["build"][1]["writes"]["lib/service.rb"] = "module Service; end\n" }
    run = start(screen_checks: [counting_screen_check(counter)], spec_command: [RbConfig.ruby, "{spec}"])
    execute(run, data: data)
    assert_reused_screen_check(run, counter: counter)
  end

  def test_verify_reruns_screen_checks_when_view_file_changes
    counter = File.join(tmp, "screen_view_runs.log")
    run = start(screen_checks: [counting_screen_check(counter)], spec_command: [RbConfig.ruby, "{spec}"])
    execute(run, data: view_change_rebuild_script)
    assert_equal 2, File.readlines(counter).length
    refute verification_of(run).key?("screen_check_provenance")
  end

  def test_ui_ticket_without_screen_checks_does_not_reask_person_on_test_only_diff
    runner = Giraffe::Runners::Scripted.new(ui_human_look_test_only_script)
    run = start(spec_command: [RbConfig.ruby, "{spec}"])
    execute(run, data: runner)
    run.answer(run.state["questions"].first["id"], text: "Looks great on mobile")
    assert_no_second_human_question(run, runner: runner)
  end

  private

  def counting_screen_check(counter)
    code = "File.open(#{counter.inspect}, 'a') { |f| f.puts('ran') }; File.write(File.join(ARGV[0], 'hud.png'), 'pixels')"
    [RbConfig.ruby, "-e", code, "{shots}"]
  end

  def test_only_rebuild_script
    spec_rebuild_script.tap { |data| data["audit"] = [ruled(looks_fine("hud.png"))] * 2 }
  end

  def view_change_rebuild_script
    test_only_rebuild_script.tap { |data| data["build"][1]["writes"]["app/views/home.html.erb"] = "<h1>Updated</h1>\n" }
  end

  def ui_human_look_test_only_script
    spec_rebuild_script.tap do |data|
      data["triage"][0]["ui"] = true
      data["audit"] *= 2
    end
  end

  def spec_rebuild_script
    data = script
    data["build"][0]["writes"]["test/x_test.rb"] = "exit 0\n"
    data["build"] << {"output" => {"questions" => [], "summary" => "Fix spec"}, "writes" => {"test/x_test.rb" => pinning_spec}}
    data.merge("review" => data["review"] * 2, "spec_audit" => [audit_of("test/x_test.rb:1")] * 2)
  end

  def assert_reused_screen_check(run, counter:)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 1, File.readlines(counter).length
    prov = verification_of(run).fetch("screen_check_provenance")
    assert_match(/\Ano view changes since \h{7}\z/, prov["skipped_reason"])
    assert_match(/\A\h{40}\z/, prov["reused_from_sha"])
  end

  def assert_no_second_human_question(run, runner:)
    execute(run, data: runner)
    assert_equal "draft_pr", run.state["status"]
    assert_match(/\Ano view changes since \h{7}\z/, verification_of(run).dig("screen_check_provenance", "skipped_reason"))
  end
end
