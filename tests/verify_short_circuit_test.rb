# frozen_string_literal: true

require "minitest/autorun"
require "delegate"
require "fileutils"
require "json"
require "rbconfig"
require "tmpdir"
require_relative "../lib/giraffe/harness"

# VERIFY stops at the first reason a candidate is red, and does not run its checks twice for one candidate.
module VerifyShortCircuit
  ROOT = File.expand_path("..", __dir__)

  # Passes every call to the real checks and remembers the commands it was given.
  class CountingChecks < SimpleDelegator
    attr_reader :runs

    def initialize(checks)
      super
      @runs = []
    end

    def run(tree, commands:, **options)
      @runs << commands
      super
    end

    def count_of(commands) = @runs.count(commands)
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
end

class VerifyShortCircuitTest < Minitest::Test
  SPEC = "test/greeting_test.rb"
  LINT = [[RbConfig.ruby, "-e", "exit 0"]].freeze

  def setup
    @tmp = Dir.mktmpdir("giraffe-verify-short-circuit-")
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
    ENV["PR_GRAPH_TEMPER_BIN"] = File.join(VerifyShortCircuit::ROOT, "evals/fixtures/fake_temper.rb")
    File.write(ENV["FAKE_TEMPER_CONTEXT"], JSON.generate("context" => "+test/runs", "rows" => [], "contents" => {}, "artifacts" => [], "shapes" => {}))
    @github = VerifyShortCircuit::FakeGitHub.new
  end

  def teardown
    ENV.replace(@old_env)
    FileUtils.remove_entry(@tmp)
  end

  def config(**overrides)
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => @repo, "runs_dir" => File.join(@tmp, "runs"),
      "github_repo" => "example/app", "base" => "origin/main", "sandbox_checks" => false,
      "checks" => [[RbConfig.ruby, "-e", "abort 'wrong greeting' unless File.read('app.rb').include?('fixed')"]],
      "spec_command" => [RbConfig.ruby, "{spec}"], "runner" => "scripted", "context" => "+test/runs").merge(overrides.transform_keys(&:to_s)))
  end

  def ticket = {"id" => "DEMO-1", "title" => "Show the requested greeting", "description" => "Show fixed and preserve existing inputs."}
  def clauses = %w[outcome:greeting constraint:input]
  def copy(value) = Marshal.load(Marshal.dump(value))
  def calls_to(role) = @runner.calls.select { |call| call[:step] == role }

  def script(writes_a_spec: false)
    data = {"triage" => [triage], "investigate" => Array.new(3) { {"questions" => [], "summary" => "Greeting is in app.rb", "findings" => []} },
            "plan" => [plan], "review" => [{"questions" => [], "summary" => "No blocking findings", "findings" => []}] * 2,
            "audit" => [audit("met")], "build" => [build_writing(writes_a_spec), nothing_to_change, nothing_to_change],
            "pr_body" => [{"questions" => [], "title" => "Show requested greeting", "body" => "## Description\nChanges greeting.\n\n## Notes\nExecutable checks passed."}]}
    data
  end

  def triage
    {"questions" => [], "summary" => "A requested greeting change", "ui" => false, "bug" => false, "outcome_register" => {
      "why" => "People need the requested greeting.", "actors" => [{"id" => "actor:user", "situation" => "A person reading a greeting."}],
      "positive_postconditions" => [{"id" => clauses[0], "statement" => "People see the requested greeting."}],
      "negative_face" => [{"id" => clauses[1], "statement" => "Existing input remains readable."}], "declared_gaps" => []}}
  end

  def plan
    {"questions" => [], "ui" => false,
     "implementation_plan" => {"steps" => [{"id" => "greeting", "classification" => "CONFORM", "intent" => "Change greeting and preserve input behavior",
                                            "outcome_ids" => clauses, "evidence" => [{"role" => "existing_pattern", "kind" => "codebase", "ref" => "app.rb:1", "claim" => "Greeting is emitted here"}]}]},
     "test_plan" => {"coverage" => clauses.map { |id| {"outcome_id" => id, "status" => "planned", "planned_node" => "VERIFY", "strategy" => "Execute the greeting check"} }}}
  end

  # A spec in the diff is what would make VERIFY ask for a spec audit and prove mutations, were it not stopped.
  def build_writing(writes_a_spec)
    writes = {"app.rb" => "puts 'fixed'\n"}
    writes[SPEC] = "puts 'spec'\n" if writes_a_spec
    {"output" => {"questions" => [], "summary" => "Updated greeting"}, "writes" => writes}
  end

  def nothing_to_change = {"output" => {"questions" => [], "summary" => "Nothing to change"}}

  def audit(verdict, reason: "Executed checks pass")
    rows = clauses.map { |id| {"clause_id" => id, "verdict" => "met", "evidence" => [{"ref" => "app.rb:1", "note" => reason}]} }
    rows[0] = {"clause_id" => clauses[0], "verdict" => verdict, "reason" => reason} unless verdict == "met"
    {"questions" => [], "clauses" => rows, "missed" => [], "screens" => []}
  end

  def start(**overrides) = Giraffe::Run.start(config(**overrides), ticket: ticket)

  def counting_checks(run) = VerifyShortCircuit::CountingChecks.new(Giraffe::Checks.new(run.config, command: @command))

  def execute(run, data, checks)
    @runner = data.is_a?(Giraffe::Runners::Scripted) ? data : Giraffe::Runners::Scripted.new(data)
    Giraffe::Harness.new(run, runner: @runner, github: @github, checks: checks).run
  end

  def verification_of(run)
    record = run.coordinator.snapshot["artifacts"].find { |row| row["family"] == "verification" && row["status"] == "current" }
    JSON.parse(File.read(File.join(run.directory, record["content_ref"])))
  end

  def assert_nothing_beyond_the_checks_ran(checks, run)
    assert_empty calls_to("spec_audit"), "no spec audit is paid for on a candidate that is already red"
    assert_empty checks.runs.select { |commands| commands.include?([RbConfig.ruby, SPEC]) }, "and no mutation proof runs the spec"
    assert_empty @github.calls
    assert_includes calls_to("build").last[:prompt], verification_of(run)["reason"]
  end

  def red_run(audit_output, **overrides)
    data = script(writes_a_spec: true)
    data["audit"] = [audit_output]
    run = start(**overrides)
    checks = counting_checks(run)
    execute(run, data, checks)
    [run, checks]
  end

  def test_an_unmet_clause_sends_verify_red_before_the_spec_audit_and_mutation_proofs
    run, checks = red_run(audit("unmet", reason: "The greeting is still hello"))
    proof = verification_of(run)
    assert_equal 1, proof["failures"]
    assert_includes proof["reason"], "ac_audit found unmet criteria"
    assert_includes proof["reason"], clauses[0]
    refute proof.key?("spec_audit")
    refute proof.key?("mutation_proofs")
    assert_equal 1, calls_to("audit").length
    assert_nothing_beyond_the_checks_ran(checks, run)
  end

  def test_an_unverifiable_clause_parks_verify_without_starting_a_repair
    run, checks = red_run(audit("unverifiable", reason: "Nothing here can observe it"))
    assert_equal "waiting_for_answers", run.state["status"]
    assert_equal "verify", run.state.dig("questions", 0, "role")
    assert_includes run.state.dig("questions", 0, "text"), "Nothing here can observe it"
    assert_equal 1, calls_to("build").length
    assert_empty calls_to("spec_audit")
    refute checks.runs.flatten(1).include?([RbConfig.ruby, SPEC])
    assert_empty @github.calls
  end

  def test_an_answer_that_still_leaves_verify_unverifiable_routes_a_repair
    data = script
    red = audit("unverifiable", reason: "No command evidence")
    data["audit"] = [red, red]
    run = start
    checks = counting_checks(run)
    execute(run, data, checks)
    run.answer(run.state.dig("questions", 0, "id"), text: "No one has run it yet")
    execute(run, @runner, checks)
    assert_equal "Acceptance criteria remain unverifiable", verification_of(run)["reason"]
    assert_equal 2, calls_to("build").length
    assert_equal "build", run.state.dig("questions", 0, "role")
  end

  def test_a_failed_check_still_goes_red_before_any_audit
    run, checks = red_run(audit("met"), lint: [[RbConfig.ruby, "-e", "exit 1"]])
    assert_equal "Executable verification failed", verification_of(run)["reason"]
    assert_empty calls_to("audit")
    assert_nothing_beyond_the_checks_ran(checks, run)
  end

  def test_a_broken_screen_still_goes_red_before_the_spec_audit
    broken = audit("met").merge("screens" => [{"name" => "hood.png", "verdict" => "broken", "note" => "The line runs off the right edge"}])
    draws = [RbConfig.ruby, "-e", "File.write(File.join(ARGV[0], 'hood.png'), 'pixels')", "{shots}"]
    run, checks = red_run(broken, screen_checks: [draws])
    assert_equal "Screens look broken: hood.png: The line runs off the right edge", verification_of(run)["reason"]
    assert_equal 1, calls_to("audit").length
    assert_nothing_beyond_the_checks_ran(checks, run)
  end

  def test_answering_look_runs_no_check_a_second_time
    data = script
    data["triage"][0]["ui"] = true
    data["build"] = [build_writing(false)]
    run = start(lint: LINT, workflow: {"finish" => "PUBLISH"})
    checks = counting_checks(run)
    suite = run.config["checks"] + run.config["lint"]
    execute(run, data, checks)
    assert_equal "waiting_for_answers", run.state["status"]
    assert_equal 1, checks.count_of(suite), "a first entry runs the checks before anyone is asked to look"
    candidate = @git.head(File.join(run.directory, "worktree"))
    assert_includes run.state["runtime"]["verify_checks_cache"].keys, candidate
    run.answer(run.state["questions"].first["id"], text: "All of it is on the screen")
    execute(run, @runner, checks)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 1, checks.count_of(suite), "the answer resumes VERIFY on the results already in hand"
    assert_equal 1, calls_to("audit").length
  end

  # What the cache itself keeps and gives back, without a run.
  class FakeRun
    attr_reader :state, :config

    def initialize(config) = (@config, @state = config, {"runtime" => {}})

    def checkpoint(key, value:)
      @state["runtime"][key] = value
    end
  end

  SETTINGS = {"checks" => [["test"]], "lint" => [["lint"]], "sandbox_checks" => false, "check_timeout" => 60}.freeze
  PASSED = [{"command" => ["test"], "exit_code" => 0, "excerpt" => "ok"}, {"command" => ["lint"], "exit_code" => 0, "excerpt" => "ok"}].freeze
  FAILED = [{"command" => ["test"], "exit_code" => 1, "excerpt" => "boom"}].freeze

  def cache(**settings)
    Giraffe::Steps::Verify::ChecksCache.new(FakeRun.new(SETTINGS.merge(settings.transform_keys(&:to_s))))
  end

  def stored(cache, candidate, results)
    cache.store(candidate, results: results)
    cache
  end

  def test_a_first_entry_has_nothing_to_reuse
    assert_nil cache.fetch("a" * 40)
  end

  def test_passing_results_come_back_for_the_same_candidate_and_settings
    assert_equal PASSED, stored(cache, "a" * 40, PASSED).fetch("a" * 40)
  end

  def test_a_different_candidate_runs_the_checks_again
    assert_nil stored(cache, "a" * 40, PASSED).fetch("b" * 40)
  end

  def test_changed_check_settings_run_the_checks_again
    first = FakeRun.new(SETTINGS)
    Giraffe::Steps::Verify::ChecksCache.new(first).store("a" * 40, results: PASSED)
    SETTINGS.keys.zip([[["other"]], [], true, 5]).each do |key, value|
      changed = FakeRun.new(SETTINGS.merge(key => value))
      changed.state["runtime"] = first.state["runtime"]
      assert_nil Giraffe::Steps::Verify::ChecksCache.new(changed).fetch("a" * 40), "#{key} changed"
    end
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
