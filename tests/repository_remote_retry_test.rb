# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe"

class RepositoryRemoteRetryTest < Minitest::Test
  Flaky = Struct.new(:message, :failures, :calls, keyword_init: true) do
    def run!(*, **)
      self.calls += 1
      raise Giraffe::Error, message if calls <= failures
      ""
    end
  end

  def flaky(message:, failures:) = Flaky.new(message: message, failures: failures, calls: 0)

  def repo(command:, sleeps:) = Giraffe::Repository.new(command: command, sleeper: sleeps.method(:push))

  def test_push_retries_transient_failure_with_backoff
    sleeps = []
    command = flaky(message: "git failed (128): Recv failure: Operation timed out", failures: 2)
    repo(command: command, sleeps: sleeps).push(".", "b")
    assert_equal [3, [1, 2]], [command.calls, sleeps]
  end

  def test_fetch_exhausts_after_three_attempts
    sleeps = []
    command = flaky(message: "git failed (128): Could not resolve host", failures: 9)
    error = assert_raises(Giraffe::Error) { repo(command: command, sleeps: sleeps).call(".", "fetch", "origin") }
    assert_match(/resolve host/, error.message)
    assert_equal [3, [1, 2]], [command.calls, sleeps]
  end

  def test_permanent_push_failure_is_not_retried
    sleeps = []
    message = "git failed (1): ! [rejected] non-fast-forward (Recv failure: Operation timed out)"
    command = flaky(message: message, failures: 9)
    assert_raises(Giraffe::Error) { repo(command: command, sleeps: sleeps).push(".", "b") }
    assert_equal [1, []], [command.calls, sleeps]
  end

  def test_local_command_is_not_retried
    sleeps = []
    command = flaky(message: "git failed (128): Operation timed out", failures: 9)
    assert_raises(Giraffe::Error) { repo(command: command, sleeps: sleeps).head(".") }
    assert_equal [1, []], [command.calls, sleeps]
  end
end
