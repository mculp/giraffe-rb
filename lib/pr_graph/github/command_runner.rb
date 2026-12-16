# frozen_string_literal: true

require "open3"
require_relative "../records/process_group"

module PrGraph
  class CommandRunner
    class CommandError < ContractError; end
    Pipes = Data.define(:input, :output, :errors, :waiter)

    def initialize(timeout_seconds: 30) = @timeout_seconds = timeout_seconds

    def capture(*command)
      pipes = Pipes.new(*Open3.popen3(*command, pgroup: true))
      read(pipes, label: command.take(3).join(" "))
    ensure
      pipes&.output&.close
      pipes&.errors&.close
    end

    private

    attr_reader :timeout_seconds

    def read(pipes, label:)
      pipes.input.close
      output = Thread.new { pipes.output.read }
      errors = Thread.new { pipes.errors.read }
      wait(pipes.waiter, label: label)
      checked_output(pipes.waiter.value, output: output.value, error: errors.value, label: label)
    end

    def wait(waiter, label:)
      return if waiter.join(timeout_seconds)
      ProcessGroup.terminate(waiter.pid)
      raise CommandError, "command timed out after #{timeout_seconds}s: #{label}"
    end

    def checked_output(status, output:, error:, label:)
      raise CommandError, "command failed: #{label}: #{error.strip}" unless status.success?
      output
    end
  end
end
