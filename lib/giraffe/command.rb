# frozen_string_literal: true

require_relative "errors"
require_relative "command/invocation"
require_relative "command/execution"

module Giraffe
  # Argument arrays only; shell commands for project checks are explicit, sandboxed inputs.
  class Command
    LIMIT = 2_000_000
    # The environment any child may inherit; a caller adds what its own child needs.
    BASE_ENV = %w[PATH HOME TMPDIR LANG LC_ALL USER].freeze
    # What project code may inherit: never a controller, model, GitHub, Linear or Temper credential.
    PROJECT_ENV = [*BASE_ENV, "SHELL", "GEM_HOME", "GEM_PATH", "BUNDLE_PATH"].freeze
    TAIL_CHARS = 1_000

    # The end of some output, for a reason that has to stay short. Its line breaks stay: joining lines could
    # make a secret pattern out of text that redaction had no reason to touch.
    def self.tail(output)
      text = output.strip
      text[-TAIL_CHARS..] || text
    end

    # Ends what the thread is running through any command, and whatever it would run next, as a cancelled run would.
    def self.stop(thread) = thread.thread_variable_set(:giraffe_command_stopped, true)
    def self.stopped? = Thread.current.thread_variable_get(:giraffe_command_stopped) == true

    # Runs the block's commands although the run or the thread was stopped, for what has to be put back either way.
    # Each still has its own time limit.
    def self.cleanup
      thread, before = Thread.current, cleaning_up?
      thread.thread_variable_set(:giraffe_command_cleanup, true)
      yield
    ensure
      thread.thread_variable_set(:giraffe_command_cleanup, before)
    end

    def self.cleaning_up? = Thread.current.thread_variable_get(:giraffe_command_cleanup) == true

    def initialize(cancelled: -> { false })
      @cancelled = cancelled
    end

    def capture(argv, cwd:, **options)
      invocation = Invocation.build(argv: argv, cwd: cwd, limit: LIMIT, **options)
      Execution.new(invocation: invocation, cancelled: cancelled).call
    end

    def run!(argv, **options)
      result = capture(argv, **options)
      raise Error, "#{argv.first} failed (#{result['status']}): #{self.class.tail(result['stderr'])}" unless result["status"].zero?
      result.fetch("stdout")
    end

    private

    attr_reader :cancelled
  end
end
