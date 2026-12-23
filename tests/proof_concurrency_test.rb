# frozen_string_literal: true

require_relative "support/harness_fixture"
require_relative "../lib/giraffe/proof_concurrency"

class ProofConcurrencyTest < Minitest::Test
  VARIABLE = Giraffe::ProofConcurrency::VARIABLE

  def test_four_unless_something_says_otherwise
    assert_equal 4, resolve
    assert_equal 4, Giraffe::ProofConcurrency.resolve(env: {})
  end

  def test_the_environment_or_check_env_can_say
    assert_equal [1, 2, 3, 4], %w[1 2 3 4].map { |value| resolve(env: value) }
    assert_equal [1, 2, 3, 4], %w[1 2 3 4].map { |value| resolve(check_env: value) }
  end

  def test_the_environment_wins
    assert_equal 1, resolve(env: "1", check_env: "3")
    assert_equal 2, resolve(env: "2", check_env: "abc"), "a stored setting can be corrected without editing it"
  end

  def test_more_than_the_maximum_is_the_maximum
    assert_equal [4, 4], %w[5 100].map { |value| resolve(env: value) }
  end

  def test_anything_else_is_refused_by_name
    ["", "0", "-1", "abc", "1.5", "2 ", "1\n", "0x2"].product(%i[env check_env]).each do |value, source|
      error = assert_raises(Giraffe::Error) { resolve(source => value) }
      assert_equal "GIRAFFE_PROOF_CONCURRENCY must be a whole number from 1 to 4, not #{value.inspect}", error.message
    end
  end

  private

  def resolve(env: nil, check_env: nil)
    Giraffe::ProofConcurrency.resolve(env: {VARIABLE => env}.compact, config: {"check_env" => {VARIABLE => check_env}.compact})
  end
end

# Whole runs, with every check command VERIFY starts written down beside the thread it started on.
class VerifyProofConcurrencyTest < Minitest::Test
  include HarnessFixture

  VARIABLE = Giraffe::ProofConcurrency::VARIABLE
  LINT = [[RbConfig.ruby, "-e", "exit 0"], [RbConfig.ruby, "-e", "exit"]].freeze
  SPEC = <<~RUBY
    require "minitest/autorun"
    require_relative "../app"
    class GreetingTest < Minitest::Test
      def test_greeting = assert_equal("Hello Ada", greeting("Ada"))
    end
  RUBY

  class ThreadRecordingCommand < Giraffe::Command
    Started = Data.define(:argv, :cwd, :thread)

    attr_reader :started

    def initialize
      @started, @cancelled = Queue.new, -> { false }
    end

    def capture(argv, cwd:, **options)
      started << Started.new(argv: argv, cwd: cwd, thread: Thread.current)
      Giraffe::Command.new.capture(argv, cwd: cwd, **options)
    end

    def all = @all ||= Array.new(started.size) { started.pop }
    # REPRODUCE has proof checkouts too, but runs its own probe in them.
    def proofs = all.select { |row| row.cwd.include?(Giraffe::ProofRoot::PREFIX) && row.argv.include?("test/greeting_test.rb") }
    def lint = all.select { |row| LINT.include?(row.argv) }
  end

  # The spec unmutated and then mutated on the candidate, and the spec on the base. The regression proof wants the same
  # command on the same candidate, so it has no run of its own there.
  def test_the_regression_proof_takes_the_audits_run_of_the_candidate
    command, regression = verify(environment: nil)
    assert_equal 3, command.proofs.length
    assert_equal %w[fail pass], regression.values_at("base", "candidate").map { |side| side["result"] }
    assert_match(/1 runs, 1 assertions, 0 failures/, regression.dig("candidate", "excerpt"))
    assert_equal 2, command.lint.count { |row| row.thread != Thread.current }, "lint runs beside itself by default"
  end

  # The audit runs the spec at its line here, so the whole file still has to run on the candidate. BUILD lints too.
  def test_one_runs_every_proof_and_lint_in_turn
    command, = verify(environment: "1", spec_command: [RbConfig.ruby, "{spec}", "--seed={line}"], check_env: {VARIABLE => "4"})
    assert_equal [4, 4], [command.proofs.length, command.lint.length]
    assert_equal [Thread.current], (command.proofs + command.lint).map(&:thread).uniq
  end

  # Only BUILD's lint ran.
  def test_a_setting_that_means_nothing_stops_verify_before_it_runs_anything
    command = ThreadRecordingCommand.new
    error = assert_raises(Giraffe::Error) { run_with(command, environment: nil, check_env: {VARIABLE => "abc"}) }
    assert_match(/must be a whole number from 1 to 4, not "abc"/, error.message)
    assert_equal [2, 0], [command.lint.length, command.proofs.length]
  end

  private

  def verify(**options)
    command = ThreadRecordingCommand.new
    run = run_with(command, **options)
    assert_equal "draft_pr", run.state["status"]
    [command, verification_of(run).fetch("regression")]
  end

  def run_with(command, environment:, **overrides)
    data = bug_script.tap { |script| script["build"][0]["writes"]["test/greeting_test.rb"] = SPEC }
    start_bug(lint: LINT, **overrides).tap do |run|
      with_environment(environment) { execute(run, data: data, checks: Giraffe::Checks.new(run.config, command: command)) }
    end
  end

  def with_environment(value)
    before, ENV[VARIABLE] = ENV[VARIABLE], value
    yield
  ensure
    ENV[VARIABLE] = before
  end
end
