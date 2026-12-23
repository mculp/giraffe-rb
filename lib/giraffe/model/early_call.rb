# frozen_string_literal: true

require_relative "../command"

module Giraffe
  class Model
    # A paid call under way on a thread of its own. The thread runs the runner and nothing else: the reservation was
    # saved before it started, and the thread that started it bills the call, so the run has one writer throughout.
    class EarlyCall
      # What the call was started for, and the repository as it was then.
      Claim = Data.define(:key, :request, :reservation, :before)

      attr_reader :claim

      def initialize(claim, &work)
        @claim = claim
        @thread = Thread.new { attempt(&work) }
      end

      def for?(key) = claim.key == key

      # Returns once the thread is done, telling its command to stop if it is still running after the grace period.
      # Without one, waits as long as the call takes.
      def wait(grace: nil)
        return if thread.join(grace)
        Command.stop(thread)
        thread.join
      end

      # What the runner returned, or raises what it raised.
      def result
        outcome = thread.value
        outcome.is_a?(StandardError) ? raise(outcome) : outcome
      end

      private

      attr_reader :thread

      def attempt
        yield
      rescue StandardError => error
        error
      end
    end
  end
end
