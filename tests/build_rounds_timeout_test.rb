# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/steps/build/rounds"

class BuildRoundsTimeoutTest < Minitest::Test
  FakeGit = Struct.new(:sha) do
    def head(_wt) = sha
    def diff(_wt, _base) = "diff --git a/app.rb b/app.rb\n"
  end

  FakeRun = Struct.new(:config, :state) do
    def checkpoint(_key, value:) = nil
  end

  class FakeContext
    attr_reader :git, :run, :check_runs, :review_calls

    def initialize(check_sequence:, sha: "a" * 40)
      @git = FakeGit.new(sha)
      @run = FakeRun.new({"max_fix_rounds" => 2}, {"runtime" => {"calls" => {}, "build_commits" => {}}})
      @check_sequence = check_sequence.dup
      @check_runs = 0
      @review_calls = []
    end

    def worktree = "/tmp/fake-wt"
    def base_sha = "0" * 40
    def attempt = "att-1"
    def runtime = @run.state.fetch("runtime")
    def checkpoint(_key, value:) = nil

    def read_only_checks
      @check_runs += 1
      @check_sequence.shift || [{"command" => ["bin/test"], "exit_code" => 0, "excerpt" => ""}]
    end

    def ask(role, inputs:, unit: nil)
      @review_calls << [role, unit, inputs["checks"]]
      {"questions" => [], "summary" => "Reviewed", "findings" => []}
    end
  end

  def test_transient_exit_124_timeout_is_not_cached_on_unchanged_head
    context = FakeContext.new(check_sequence: [
      [{"command" => ["bin/test"], "exit_code" => Giraffe::Checks::OVER_LIMIT, "excerpt" => "command timed out"}],
      [{"command" => ["bin/test"], "exit_code" => 0, "excerpt" => "ok"}]
    ])
    rounds = Giraffe::Steps::Build::Rounds.new(context, {"steps" => []})
    rounds.define_singleton_method(:fix) { |_round| nil } # Zero-edit fix leaves HEAD unchanged

    reviewed = rounds.call
    assert reviewed.passes?, "expected second pass on unchanged HEAD to re-run checks and pass after exit-124 timeout"
    assert_equal 2, context.check_runs
    assert_equal 2, context.review_calls.size
  end

  def test_deterministic_non_timeout_failure_stays_cached_on_unchanged_head
    context = FakeContext.new(check_sequence: [
      [{"command" => ["bin/test"], "exit_code" => 1, "excerpt" => "1 failure"}],
      [{"command" => ["bin/test"], "exit_code" => 0, "excerpt" => "should not run"}]
    ])
    rounds = Giraffe::Steps::Build::Rounds.new(context, {"steps" => []})
    rounds.define_singleton_method(:fix) { |_round| nil } # Zero-edit fix leaves HEAD unchanged

    error = assert_raises(Giraffe::Error) { rounds.call }
    assert_equal Giraffe::Steps::Build::RoundProgress::LIMIT_REASON, error.message
    assert_equal 1, context.check_runs
    assert_equal 1, context.review_calls.size
  end
end
