# frozen_string_literal: true

require "minitest/autorun"
require "forwardable"
require "fileutils"
require "json"
require "rbconfig"
require "tmpdir"
require_relative "../lib/giraffe/harness"
require_relative "support/control_verify_responses"

# VERIFY stops at the first reason a candidate is red, and does not run its checks twice for one candidate.
module VerifyShortCircuit
  ROOT = File.expand_path("..", __dir__)

  # Passes every call to the real checks and remembers the commands it was given.
  class CountingChecks
    extend Forwardable

    def_delegator :checks, :run_tool

    def initialize(checks)
      @checks = checks
      @runs = []
    end

    attr_reader :runs

    def run(tree, commands:, **options)
      runs << commands
      checks.run(tree, commands: commands, **options)
    end

    def count_of(commands) = runs.count(commands)

    private

    attr_reader :checks
  end

  class FakeGitHub
    attr_reader :calls

    def initialize = @calls = []

    def publish(**args)
      calls << args
      sha = Giraffe::Git.new.head(args.fetch(:worktree))
      {"schema_version" => 1, "action" => "created", "observed_at" => "2026-10-31T12:00:00Z",
       "repository" => {"id" => "repo-1", "name_with_owner" => "example/app"},
       "pull_request" => pull_request(args, sha: sha)}
    end

    private

    def pull_request(args, sha:)
      {"id" => "pr-1", "number" => 12, "url" => "https://github.com/example/app/pull/12",
       "base_ref" => args[:base], "head_ref" => args[:head], "head_sha" => sha,
       "is_draft" => true, "state" => "open", "updated_at" => "2026-10-31T12:00:00Z"}
    end
  end
end
require_relative "support/control_verify_fixture"

class VerifyShortCircuitTest < Minitest::Test
  include ControlVerifyFixture

  def test_an_unmet_clause_sends_verify_red_before_the_spec_audit_and_mutation_proofs
    run, checks = red_run(audit("unmet", reason: "The greeting is still hello"))
    proof = verification_of(run)
    assert_unmet_proof(proof)
    assert_checks_short_circuit(checks: checks, run: run)
  end

  private def assert_unmet_proof(proof)
    assert_equal 1, proof["failures"]
    assert_includes proof["reason"], "ac_audit found unmet criteria"
    assert_includes proof["reason"], clauses[0]
    refute proof.key?("spec_audit")
    refute proof.key?("mutation_proofs")
  end

  private def assert_checks_short_circuit(checks:, run:)
    assert_equal 1, calls_to("audit").length
    assert_nothing_beyond_the_checks_ran(checks, run: run)
  end

  def test_an_unverifiable_clause_parks_verify_without_starting_a_repair
    run, checks = red_run(audit("unverifiable", reason: "Nothing here can observe it"))
    assert_verification_question(run)
    assert_no_repair(checks)
  end

  private def assert_verification_question(run)
    assert_equal "waiting_for_answers", run.state["status"]
    assert_equal "verify", run.state.dig("questions", 0, "role")
    assert_includes run.state.dig("questions", 0, "text"), "Nothing here can observe it"
  end

  private def assert_no_repair(checks)
    assert_equal 1, calls_to("build").length
    assert_empty calls_to("spec_audit")
    refute checks.runs.flatten(1).include?([RbConfig.ruby, SPEC])
    assert_empty github.calls
  end

  def test_an_answer_that_still_leaves_verify_unverifiable_routes_a_repair
    data = repeated_unverifiable_audit
    run = start
    checks = counting_checks(run)
    answer_unverifiable_question(run: run, data: data, checks: checks)
    assert_verify_routed_to_build(run)
  end

  private def repeated_unverifiable_audit
    data = script
    red = audit("unverifiable", reason: "No command evidence")
    data["audit"] = [red, red]
    data
  end

  private def answer_unverifiable_question(run:, data:, checks:)
    execute(run, data: data, checks: checks)
    run.answer(run.state.dig("questions", 0, "id"), text: "No one has run it yet")
    execute(run, data: runner, checks: checks)
  end

  private def assert_verify_routed_to_build(run)
    assert_equal "Acceptance criteria remain unverifiable", verification_of(run)["reason"]
    assert_equal 2, calls_to("build").length
    assert_equal "build", run.state.dig("questions", 0, "role")
  end
end

class VerifyFailureOrderTest < Minitest::Test
  include ControlVerifyFixture

  def test_a_failed_check_still_goes_red_before_any_audit
    run, checks = red_run(audit("met"), lint: [[RbConfig.ruby, "-e", "exit 1"]])
    assert_equal "Executable verification failed", verification_of(run)["reason"]
    assert_empty calls_to("audit")
    assert_nothing_beyond_the_checks_ran(checks, run: run)
  end

  def test_a_broken_screen_still_goes_red_before_the_spec_audit
    broken, draws = broken_screen_script
    run, checks = red_run(broken, screen_checks: [draws])
    assert_equal "Screens look broken: hood.png: The line runs off the right edge", verification_of(run)["reason"]
    assert_equal 1, calls_to("audit").length
    assert_nothing_beyond_the_checks_ran(checks, run: run)
  end

  private def broken_screen_script
    broken = audit("met").merge("screens" => [{"name" => "hood.png", "verdict" => "broken", "note" => "The line runs off the right edge"}])
    draws = [RbConfig.ruby, "-e", "File.write(File.join(ARGV[0], 'hood.png'), 'pixels')", "{shots}"]
    [broken, draws]
  end
end

class VerifyLookResumeTest < Minitest::Test
  include ControlVerifyFixture

  Session = Data.define(:run, :checks, :suite)

  def test_answering_look_runs_no_check_a_second_time
    data = scripted_ui
    session = run_ui_verification(data)
    assert_checks_cached(session)
    assert_resumed_ui_verification(session)
  end

  private def scripted_ui
    data = script
    data["triage"][0]["ui"] = true
    data["build"] = [build_writing(false)]
    data
  end

  private def run_ui_verification(data)
    run = start(lint: LINT, workflow: {"finish" => "PUBLISH"})
    checks = counting_checks(run)
    suite = run.config["checks"] + run.config["lint"]
    execute(run, data: data, checks: checks)
    Session.new(run: run, checks: checks, suite: suite)
  end

  private def assert_checks_cached(session)
    assert_equal "waiting_for_answers", session.run.state["status"]
    assert_equal 1, session.checks.count_of(session.suite), "a first entry runs the checks before anyone is asked to look"
    candidate = git.head(File.join(session.run.directory, "worktree"))
    assert_includes session.run.state["runtime"]["verify_checks_cache"].keys, candidate
  end

  private def assert_resumed_ui_verification(session)
    session.run.answer(session.run.state["questions"].first["id"], text: "All of it is on the screen")
    execute(session.run, data: runner, checks: session.checks)
    assert_equal "draft_pr", session.run.state["status"]
    assert_equal 1, session.checks.count_of(session.suite), "the answer resumes VERIFY on the results already in hand"
    assert_equal 1, calls_to("audit").length
  end

  # What the cache itself keeps and gives back, without a run.
end

class VerifyChecksCacheTest < Minitest::Test
  class FakeRun
    attr_reader :state, :config

    def initialize(config) = (@config, @state = config, {"runtime" => {}})

    def checkpoint(key, value:)
      state["runtime"][key] = value
    end
  end

  SETTINGS = {"checks" => [["test"]], "lint" => [["lint"]], "sandbox_checks" => false, "check_timeout" => 60}.freeze
  PASSED = [{"command" => ["test"], "exit_code" => 0, "excerpt" => "ok"}, {"command" => ["lint"], "exit_code" => 0, "excerpt" => "ok"}].freeze
  FAILED = [{"command" => ["test"], "exit_code" => 1, "excerpt" => "boom"}].freeze

  private def cache(**settings)
    Giraffe::Steps::Verify::ChecksCache.new(FakeRun.new(SETTINGS.merge(settings.transform_keys(&:to_s))))
  end

  private def stored(cache, candidate:, results:)
    cache.store(candidate, results: results)
    cache
  end

  def test_a_first_entry_has_nothing_to_reuse
    assert_nil cache.fetch("a" * 40)
  end

  def test_passing_results_come_back_for_the_same_candidate_and_settings
    assert_equal PASSED, stored(cache, candidate: "a" * 40, results: PASSED).fetch("a" * 40)
  end

  def test_a_different_candidate_runs_the_checks_again
    assert_nil stored(cache, candidate: "a" * 40, results: PASSED).fetch("b" * 40)
  end

  def test_changed_check_settings_run_the_checks_again
    first = FakeRun.new(SETTINGS)
    Giraffe::Steps::Verify::ChecksCache.new(first).store("a" * 40, results: PASSED)
    SETTINGS.keys.zip([[["other"]], [], true, 5]).each { |key, value| assert_stale_cache(first, key: key, value: value) }
  end

  private def assert_stale_cache(first, key:, value:)
    changed = FakeRun.new(SETTINGS.merge(key => value))
    changed.state["runtime"] = first.state["runtime"]
    assert_nil Giraffe::Steps::Verify::ChecksCache.new(changed).fetch("a" * 40), "#{key} changed"
  end

  def test_a_failing_run_is_not_kept
    run = FakeRun.new(SETTINGS)
    kept = Giraffe::Steps::Verify::ChecksCache.new(run)
    kept.store("a" * 40, results: FAILED)
    assert_nil kept.fetch("a" * 40)
    assert_empty run.state["runtime"]
  end

  def test_a_failing_entry_that_was_somehow_stored_is_not_reused
    run = FakeRun.new(SETTINGS)
    run.checkpoint("verify_checks_cache", value: {"a" * 40 => {"digest" => Giraffe::Steps::Verify::ChecksCache.new(run).digest, "results" => FAILED}})
    assert_nil Giraffe::Steps::Verify::ChecksCache.new(run).fetch("a" * 40)
  end
end
