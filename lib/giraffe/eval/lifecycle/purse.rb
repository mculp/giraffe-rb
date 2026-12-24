# frozen_string_literal: true

require_relative "../../command"

module Giraffe
  module Eval
    module Lifecycle
      # The bench's spending cap. A trial's whole allowance is held from its start, so trials that run side by side cannot
      # spend more than the cap between them.
      class Purse
        def initialize(cap)
          @left, @holders, @lock, @settled = cap.to_f, 0, Mutex.new, ConditionVariable.new
        end

        # Yields the allowance and then keeps only what was spent of it. Answers nil when too little is left to start.
        def spend(allowance)
          return unless lock.synchronize { hold(allowance) }
          spent = allowance
          yield(allowance).tap { |row| spent = row.fetch("cost_usd") }
        ensure
          lock.synchronize { settle(allowance - spent) } if spent
        end

        private

        attr_reader :lock, :settled, :left, :holders

        # What the trials under way do not spend can still pay for this one, so it waits for them before it gives up.
        def hold(allowance)
          settled.wait(lock) while left < allowance && holders.positive?
          return if left < allowance || Command.stopped?
          @holders = holders + 1
          change(-allowance)
        end

        def settle(unspent)
          @holders = holders - 1
          change(unspent)
          settled.broadcast
        end

        def change(amount) = @left = (left + amount).round(8)
      end
    end
  end
end
