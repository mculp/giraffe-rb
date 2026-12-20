# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/pr_graph/logs/errors"
require_relative "../lib/pr_graph/github/command_runner"
require_relative "../lib/pr_graph/github/transport"
require_relative "../lib/giraffe"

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

  def test_pr_view_and_run_view_retry
    [%w[pr view 1], %w[run view 2]].each do |argv|
      calls, sleeps, outcome = run_capture(argv: argv, results: [error("HTTP 502 Bad Gateway"), error("i/o timeout"), "ok"])
      assert_equal [3, [1, 2], "ok"], [calls, sleeps, outcome]
    end
  end

  def test_pr_edit_is_not_retried_so_stale_bodies_are_never_resent
    calls, sleeps, outcome = run_capture(argv: %w[pr edit 1 --body-file f], results: [error("i/o timeout"), "ok"])
    assert_equal [1, []], [calls, sleeps]
    assert_kind_of CommandError, outcome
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

  def test_numbers_in_urls_and_names_do_not_block_retry
    text = "Get \"https://api.github.com/repos/rejected-403/r/pulls/404\": TLS handshake timeout"
    calls, sleeps, = run_capture(argv: %w[api x], results: [error(text), "{}"])
    assert_equal [2, [1]], [calls, sleeps]
  end

  def test_invalid_json_is_not_retried
    runner = ScriptedRunner.new(["not json", '{"ok":true}'])
    transport = PrGraph::GitHub::Transport.new(runner, sleeper: ->(_) { flunk "slept" })
    assert_raises(JSON::ParserError) { transport.get("x") }
    assert_equal 1, runner.calls
  end

  WRITES = [%w[pr create], %w[api -X POST repos/o/r/issues/1/comments], %w[api repos/o/r/x -f body=hi],
            %w[api --method=PATCH x], %w[api graphql -f query=mutation{x}],
            %w[api -XPOST x], %w[api -XPATCH x], %w[api x -fbody=hi], %w[api x -Ffoo=bar]].freeze

  def test_writes_are_attempted_once
    WRITES.each do |argv|
      calls, sleeps, outcome = run_capture(argv: argv, results: [error("TLS handshake timeout"), "ok"])
      assert_equal [1, []], [calls, sleeps]
      assert_kind_of CommandError, outcome
    end
  end

  def test_graphql_read_and_explicit_get_with_fields_retry
    [%w[api graphql -f query=query{viewer{id}}], %w[api -X GET x -f per_page=1], %w[api -XGET x -fper_page=1]].each do |argv|
      calls, _sleeps, outcome = run_capture(argv: argv, results: [error("connection reset by peer"), "ok"])
      assert_equal [2, "ok"], [calls, outcome]
    end
  end

  def test_default_constructor_still_works
    runner = ScriptedRunner.new(["{}"])
    assert_equal({}, PrGraph::GitHub::Transport.new(runner).get("x"))
  end
end

class TransientGitRetryTest < Minitest::Test
  class ScriptedCommand
    attr_accessor :calls
    attr_reader :results

    def initialize(results)
      @results = results
      self.calls = 0
    end

    def run!(*_args, **_options)
      self.calls += 1
      result = results.shift
      raise result if result.is_a?(Exception)

      result
    end
  end

  def git_error(text) = Giraffe::Error.new("git failed (128): #{text}")

  def run_git(results:)
    command = ScriptedCommand.new(results)
    sleeps = []
    repo = Giraffe::Repository.new(command: command, sleeper: sleeps.method(:push))
    [command.calls, sleeps, capture_error { yield repo }].tap { |out| out[0] = command.calls }
  end

  def capture_error
    yield
  rescue Giraffe::Error => e
    e
  end

  def test_git_push_retries_recv_failure
    calls, sleeps, = run_git(results: [git_error("Recv failure: Operation timed out"), ""]) { |r| r.push(".", "b") }
    assert_equal [2, [1]], [calls, sleeps]
  end

  def test_git_remote_with_status_like_numbers_still_retries
    text = "unable to access 'https://host:4031/rejected/repo-401.git': Recv failure"
    calls, sleeps, = run_git(results: [git_error(text), ""]) { |r| r.push(".", "b") }
    assert_equal [2, [1]], [calls, sleeps]
  end

  def test_git_retries_ssh_connection_failures
    ["Connection refused", "Connection timed out"].each do |reason|
      text = "ssh: connect to host github.com port 22: #{reason}"
      calls, sleeps, = run_git(results: [git_error(text), ""]) { |r| r.call(".", "fetch", "origin") }
      assert_equal [2, [1]], [calls, sleeps]
    end
  end

  def test_git_fetch_retries_host_and_http_503
    ["Could not resolve host: github.com", "RPC failed; HTTP 503 curl 22"].each do |text|
      results = [git_error(text), git_error(text), ""]
      calls, sleeps, = run_git(results: results) { |r| r.call(".", "fetch", "origin") }
      assert_equal [3, [1, 2]], [calls, sleeps]
    end
  end

  def test_git_permanent_failures_are_attempted_once
    ["! [rejected] non-fast-forward", "Authentication failed", "fetch first",
     "Recv failure: Operation timed out; Permission denied"].each do |text|
      calls, sleeps, outcome = run_git(results: [git_error(text), ""]) { |r| r.push(".", "b") }
      assert_equal [1, [], true], [calls, sleeps, outcome.is_a?(Giraffe::Error)]
    end
  end

  def test_local_git_command_is_not_retried
    calls, sleeps, outcome = run_git(results: [git_error("Operation timed out"), ""]) { |r| r.call(".", "status") }
    assert_equal [1, []], [calls, sleeps]
    assert_kind_of Giraffe::Error, outcome
  end

  def test_git_exhaustion_raises_the_last_error_object
    errors = Array.new(3) { git_error("Recv failure: Connection reset by peer") }
    calls, sleeps, outcome = run_git(results: errors.dup) { |r| r.push(".", "b") }
    assert_same errors.last, outcome
    assert_equal [3, [1, 2]], [calls, sleeps]
  end

  def test_repository_default_sleeper_still_works
    command = ScriptedCommand.new([""])
    Giraffe::Repository.new(command: command).push(".", "b")
    assert_equal 1, command.calls
  end
end
