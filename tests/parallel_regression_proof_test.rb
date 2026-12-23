# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "tmpdir"
require_relative "../lib/giraffe/git"
require_relative "../lib/giraffe/steps/verify"
require_relative "support/core_git_repository"

# The two sides of a regression proof, on checkouts that do what each test gave them.
class ParallelRegressionProofTest < Minitest::Test
  SPEC = "test/a_test.rb"
  COMMAND = ["ruby", SPEC].freeze
  BASELINE = {"command" => COMMAND, "exit_code" => 0, "excerpt" => "from the audit", "test_summary" => [{"runs" => 1, "skips" => 0}]}.freeze

  Run = Data.define(:config)
  Context = Data.define(:git, :worktree, :run, :checks) do
    def base_sha = "base"
    def artifact(_family) = {"status" => "reproduced", "rerun" => SPEC}
  end

  # The base still has the defect, so an assertion fails there.
  class Checks
    def run(tree, commands:)
      sha = File.read(File.join(tree, "sha"))
      commands.map { |command| {"command" => command, "exit_code" => sha == "base" ? 1 : 0, "excerpt" => "ran on #{sha}", "test_summary" => [{"failures" => sha == "base" ? 1 : 0}]} }
    end
  end

  # One port for every checkout. The spec passes on both commits, and a run that finds the port taken cannot start.
  class PortChecks
    def initialize(taken_on:) = (@taken_on, @runs = taken_on, Queue.new)

    def run(tree, commands:)
      sha = File.read(File.join(tree, "sha"))
      runs << sha
      taken = sha == taken_on && runs.size <= 2
      [{"command" => commands.first, "exit_code" => taken ? 1 : 0, "excerpt" => taken ? "port in use" : "passed"}]
    end

    def shas = Array.new(runs.size) { runs.pop }

    private

    attr_reader :taken_on, :runs
  end

  class SteppedGit
    attr_reader :log

    def initialize(steps) = (@steps, @log = steps, Queue.new)

    def call(*) = "#{SPEC}\n"

    def at_commit(_worktree, sha:)
      log << [sha, Thread.current]
      steps.fetch(sha) { -> {} }.call
      Dir.mktmpdir { |tree| File.write(File.join(tree, "sha"), sha) && yield(tree) }
    ensure
      log << ["#{sha} done", Thread.current]
    end

    def logged = @logged ||= Array.new(log.size) { log.pop }
    def shas = logged.map(&:first)
    def threads = logged.map(&:last).uniq

    private

    attr_reader :steps
  end

  def setup
    @root = Dir.mktmpdir
    FileUtils.mkdir_p(File.join(root, "test"))
    File.write(File.join(root, SPEC), "spec")
  end

  def teardown = FileUtils.remove_entry(root)

  def test_the_sides_overlap
    assert_operator seconds { prove(slow_sides) }, :<, 0.28
  end

  def test_one_at_a_time_runs_the_candidate_and_then_the_base
    git = slow_sides
    assert_operator seconds { prove(git, concurrency: 1) }, :>=, 0.3
    assert_equal ["head", "head done", "base", "base done"], git.shas
    assert_equal [Thread.current], git.threads
  end

  def test_the_proof_is_the_same_either_way
    expected = {"spec" => SPEC, "base" => {"sha" => "base", "result" => "fail", "excerpt" => "ran on base"},
                "candidate" => {"sha" => "head", "result" => "pass", "excerpt" => "ran on head"}}
    assert_equal [expected] * 2, [1, 4].map { |concurrency| prove(SteppedGit.new({}), concurrency: concurrency) }
  end

  # The base fails first here, and in turn it would never have been reached.
  def test_the_candidates_error_is_the_one_raised_when_both_fail
    base_failed = Queue.new
    git = SteppedGit.new("base" => -> { base_failed << 1; raise Giraffe::Error, "base" },
                         "head" => -> { base_failed.pop; sleep 0.02; raise Giraffe::Error, "head" })
    assert_equal "head", assert_raises(Giraffe::Error) { prove(git) }.message
    assert_all_ended(git)
  end

  def test_the_bases_error_is_raised_once_the_candidate_is_done
    git = SteppedGit.new("base" => -> { raise Giraffe::Error, "base" }, "head" => -> { sleep 0.05 })
    assert_equal "base", assert_raises(Giraffe::Error) { prove(git) }.message
    assert_all_ended(git)
  end

  def test_a_side_that_only_lost_a_fixture_to_the_other_is_run_again_alone
    %w[base head].each do |loser|
      proof = prove(SteppedGit.new({}), checks: checks = PortChecks.new(taken_on: loser))
      assert_equal %w[pass pass], proof.values_at("base", "candidate").map { |side| side["result"] }
      assert_equal loser, checks.shas.last
    end
  end

  def test_a_failure_that_was_not_beside_another_run_is_not_repeated
    [{concurrency: 1}, {candidate_baselines: {COMMAND => BASELINE}}].each do |options|
      checks = PortChecks.new(taken_on: "base")
      prove(SteppedGit.new({}), checks: checks, **options)
      assert_equal 1, checks.shas.count("base")
    end
  end

  def test_a_failed_assertion_is_not_repeated
    prove(git = SteppedGit.new({}))
    assert_equal 1, git.shas.count("base")
  end

  def test_the_audits_run_of_the_same_command_stands_in_for_the_candidate
    [1, 4].each do |concurrency|
      proof = prove(git = SteppedGit.new({}), candidate_baselines: {COMMAND.dup => BASELINE}, concurrency: concurrency)
      assert_equal [["base", "base done"], "from the audit"], [git.shas, proof.dig("candidate", "excerpt")]
    end
  end

  def test_a_skip_in_the_audits_run_is_still_untested
    skipped = BASELINE.merge("test_summary" => [{"runs" => 1, "skips" => 1}])
    assert_equal "untested", prove(SteppedGit.new({}), candidate_baselines: {COMMAND => skipped}).dig("candidate", "result")
  end

  def test_the_audits_run_of_any_other_command_does_not_count
    git = SteppedGit.new({})
    proof = prove(git, candidate_baselines: {[*COMMAND, "--line=1"] => BASELINE, ["ruby", "test/b_test.rb"] => BASELINE})
    assert_equal ["base", "base done", "head", "head done"], git.shas.sort
    assert_equal "ran on head", proof.dig("candidate", "excerpt")
  end

  def test_an_incomplete_result_does_not_count
    %w[exit_code excerpt test_summary].each do |key|
      git = SteppedGit.new({})
      prove(git, candidate_baselines: {COMMAND => BASELINE.except(key)})
      assert_includes git.shas, "head", "a result without #{key}"
    end
  end

  private

  attr_reader :root

  def slow_sides = SteppedGit.new(%w[head base].to_h { |sha| [sha, -> { sleep 0.15 }] })

  def prove(git, checks: Checks.new, **options)
    context = Context.new(git: git, checks: checks, worktree: root, run: Run.new(config: {"spec_command" => ["ruby", "{spec}"]}))
    Giraffe::Steps::Verify::RegressionProof.new(context, **options).call("head")
  end

  def seconds
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
    Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
  end

  def assert_all_ended(git)
    assert_equal ["base", "base done", "head", "head done"], git.shas.sort
    refute git.threads.any?(&:alive?)
  end
end

# Which results a runner offers to other proofs, from real checkouts.
class PassedBaselinesTest < Minitest::Test
  include CoreGitRepository

  class NamedChecks
    def run(_tree, commands:) = [{"command" => commands.first, "exit_code" => commands.first == ["bad"] ? 1 : 0, "excerpt" => "ran"}]
  end

  def test_only_commands_that_passed_unmutated_are_offered
    assert_empty runner.passed_baselines
    good = runner.baseline(["good"])
    assert_raises(Giraffe::BaselineFailed) { runner.baseline(["bad"]) }
    assert_equal({["good"] => good}, runner.passed_baselines)
  end

  private

  def runner = @runner ||= Giraffe::MutationRunner.new(git: git, checks: NamedChecks.new, target: Giraffe::MutationRunner::Target.new(worktree: repo, candidate: head))
end
