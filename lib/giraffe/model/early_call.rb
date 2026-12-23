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

      def ended? = !thread.alive?

      # What the runner returned, or raises what it raised.
      def result = reveal(thread.value)

      # The block's value, or raises what it raised. The block runs once, so a call is billed once however often its
      # outcome is asked for.
      def settled(&bill) = reveal(@settled ||= attempt(&bill))

      private

      attr_reader :thread

      def reveal(outcome) = outcome.is_a?(StandardError) ? raise(outcome) : outcome

      def attempt
        yield
      rescue StandardError => error
        error
      end
    end
  end
end
