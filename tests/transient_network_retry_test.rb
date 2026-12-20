# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/pr_graph/logs/errors"
require_relative "../lib/pr_graph/github/command_runner"
require_relative "../lib/pr_graph/github/transport"

class TransientNetworkRetryTest < Minitest::Test
  class ScriptedRunner
    attr_accessor :calls
    attr_reader :results

    def initialize(results)
      @results = results
      self.calls = 0
    end

    def capture(*_command)
      self.calls += 1
      result = results.shift
      raise result if result.is_a?(Exception)

      result
    end
  end

  CommandError = PrGraph::CommandRunner::CommandError

  def error(text) = CommandError.new("command failed: gh api: #{text}")

  # Returns [attempts, sleeps, outcome] where outcome is the result or raised error.
  def run_capture(argv:, results:)
    runner = ScriptedRunner.new(results)
    sleeps = []
    outcome = outcome_of(argv:, runner:, sleeps:)
    [runner.calls, sleeps, outcome]
  end

  def outcome_of(argv:, runner:, sleeps:)
    PrGraph::GitHub::Transport.new(runner, sleeper: sleeps.method(:push)).capture("gh", *argv)
  rescue StandardError => e
    e
  end

  def test_gh_api_read_retries_tls_timeout_once
    calls, sleeps, outcome = run_capture(argv: %w[api x], results: [error("net/http: TLS handshake timeout"), "ok"])
    assert_equal [2, [1], "ok"], [calls, sleeps, outcome]
  end

  def test_pr_view_run_view_and_pr_edit_retry
    [%w[pr view 1], %w[run view 2], %w[pr edit 1]].each do |argv|
      calls, sleeps, outcome = run_capture(argv: argv, results: [error("HTTP 502 Bad Gateway"), error("i/o timeout"), "ok"])
      assert_equal [3, [1, 2], "ok"], [calls, sleeps, outcome]
    end
  end

  def test_exhausted_retries_raise_the_last_error_object
    errors = Array.new(3) { error("Service Unavailable") }
    calls, sleeps, outcome = run_capture(argv: %w[run view 1], results: errors.dup)
    assert_same errors.last, outcome
    assert_equal [3, [1, 2]], [calls, sleeps]
  end

  def test_permanent_errors_are_not_retried
    ["HTTP 401", "HTTP 403", "HTTP 404", "HTTP 422", "HTTP 403 TLS handshake timeout"].each do |text|
      calls, sleeps, outcome = run_capture(argv: %w[api x], results: [error(text), "ok"])
      assert_equal [1, []], [calls, sleeps]
      assert_kind_of CommandError, outcome
    end
  end

  def test_invalid_json_is_not_retried
    runner = ScriptedRunner.new(["not json", '{"ok":true}'])
    transport = PrGraph::GitHub::Transport.new(runner, sleeper: ->(_) { flunk "slept" })
    assert_raises(JSON::ParserError) { transport.get("x") }
    assert_equal 1, runner.calls
  end

  WRITES = [%w[pr create], %w[api -X POST repos/o/r/issues/1/comments], %w[api repos/o/r/x -f body=hi],
            %w[api --method=PATCH x], %w[api graphql -f query=mutation{x}]].freeze

  def test_writes_are_attempted_once
    WRITES.each do |argv|
      calls, sleeps, outcome = run_capture(argv: argv, results: [error("TLS handshake timeout"), "ok"])
      assert_equal [1, []], [calls, sleeps]
      assert_kind_of CommandError, outcome
    end
  end

  def test_graphql_read_and_explicit_get_with_fields_retry
    [%w[api graphql -f query=query{viewer{id}}], %w[api -X GET x -f per_page=1]].each do |argv|
      calls, _sleeps, outcome = run_capture(argv: argv, results: [error("connection reset by peer"), "ok"])
      assert_equal [2, "ok"], [calls, outcome]
    end
  end

  def test_default_constructor_still_works
    runner = ScriptedRunner.new(["{}"])
    assert_equal({}, PrGraph::GitHub::Transport.new(runner).get("x"))
  end
end
