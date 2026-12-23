# frozen_string_literal: true

require "minitest/autorun"
require "rbconfig"
require "tmpdir"
require_relative "../lib/giraffe/checks"
require_relative "../lib/giraffe/config"
require_relative "../lib/giraffe/steps/verify"
require_relative "support/core_check_fixture"

class ParallelChecksTest < Minitest::Test
  include CoreCheckFixture

  # Passes only while the other command is running too, so commands run in turn would both fail.
  MEET = <<~'SH'
    touch "$1"
    i=0
    while [ $i -lt 400 ]; do [ -e "$2" ] && exit 0; sleep 0.05; i=$((i + 1)); done
    exit 1
  SH

  def test_commands_overlap_when_asked_to
    commands = [meeting("a", other: "b"), meeting("b", other: "a")]
    assert_equal [0, 0], checks.run(tmp, commands: commands, concurrency: 4).map { |row| row["exit_code"] }
  end

  private def meeting(name, other:) = ["/bin/sh", "-c", MEET, "sh", name, other]

  def test_the_results_are_those_of_running_in_turn
    commands = [["/bin/sh", "-c", "sleep 0.2; echo first"], ["/bin/sh", "-c", "echo second; exit 3"], ["/bin/sh", "-c", "echo third"]]
    assert_equal checks.run(tmp, commands: commands), checks.run(tmp, commands: commands, concurrency: 4)
  end

  def test_commands_run_in_turn_unless_asked
    order = ["/bin/sh", "-c", "mkdir busy && sleep 0.1 && rmdir busy"]
    assert_equal [0, 0, 0], checks.run(tmp, commands: [order] * 3).map { |row| row["exit_code"] }
  end

  def test_a_command_that_cannot_start_raises_as_it_does_in_turn
    commands = [["/bin/sh", "-c", "sleep 0.1"], ["#{tmp}/missing"]]
    2.times { |index| assert_raises(Errno::ENOENT) { checks.run(tmp, commands: commands, concurrency: [1, 4][index]) } }
  end
end

class CandidateChecksTest < Minitest::Test
  Run = Data.define(:config)

  # Records how it was asked, and answers with the commands so that their order shows.
  class Context
    attr_reader :run, :calls

    def initialize(config) = (@run, @calls = Run.new(config: config), [])

    def workdir = "/work"
    def checks = self
    def read_only_checks(commands) = [:together, commands]
    def recorded_checks = yield
  end

  class ParallelContext < Context
    def checks = Recorder.new(calls)
  end

  class Recorder
    def initialize(calls) = (@calls = calls)

    def run(_workdir, commands:, concurrency: 1)
      calls << [commands, concurrency]
      commands
    end

    private

    attr_reader :calls
  end

  def test_only_lint_runs_in_parallel_and_the_order_is_the_configured_one
    context = ParallelContext.new({"checks" => [%w[a], %w[b]], "lint" => [%w[c], %w[d]], "verify_checks" => [%w[e]]})
    assert_equal [%w[a], %w[b], %w[c], %w[d], %w[e]], Giraffe::Steps::Verify::CandidateChecks.new(context).call
    assert_equal [[[%w[a], %w[b]], 1], [[%w[c], %w[d]], 4], [[%w[e]], 1]], context.calls
  end

  def test_lint_runs_only_as_many_at_once_as_allowed
    context = ParallelContext.new({"checks" => [], "lint" => [%w[c], %w[d], %w[e]]})
    Giraffe::Steps::Verify::CandidateChecks.new(context, concurrency: 2).call
    assert_equal [[[%w[c], %w[d], %w[e]], 2]], context.calls
  end

  def test_one_at_a_time_runs_lint_with_the_rest
    context = Context.new({"checks" => [%w[a]], "lint" => [%w[c], %w[d]]})
    assert_equal [:together, [%w[a], %w[c], %w[d]]], Giraffe::Steps::Verify::CandidateChecks.new(context, concurrency: 1).call
  end

  def test_a_single_lint_command_runs_with_the_rest
    context = Context.new({"checks" => [%w[a]], "lint" => [%w[c]]})
    assert_equal [:together, [%w[a], %w[c]]], Giraffe::Steps::Verify::CandidateChecks.new(context).call
  end
end
