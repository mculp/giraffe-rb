# frozen_string_literal: true

require_relative "../../command"

module Giraffe
  module Eval
    module Lifecycle
      # The bench's spending cap. A trial's whole allowance is held from its start, so trials that run side by side cannot
      # spend more than the cap between them.
      class Purse
        def initialize(cap)
          @left, @holders, @line, @lock, @settled = cap.to_f, 0, [], Mutex.new, ConditionVariable.new
        end

        # Yields the allowance and then keeps only what was spent of it. Answers nil when too little is left to start. +turn+
        # is the trial's place on the bench's list.
        def spend(allowance, turn:)
          return unless lock.synchronize { hold(allowance, turn: turn) }
          spent = allowance
          yield(allowance).tap { |row| spent = row.fetch("cost_usd") }
        ensure
          lock.synchronize { settle(allowance - spent) } if spent
        end

        private

        attr_reader :lock, :settled, :left, :holders, :line

        # What the trials under way do not spend can still pay for this one, so it waits for them before it gives up. Of those
        # that wait, the first on the list goes first, so that a ticket's second side comes before the next ticket.
        def hold(allowance, turn:)
          line.push(turn)
          settled.wait(lock) until line.min == turn && (left >= allowance || holders.zero?)
          take(allowance) unless left < allowance || Command.stopped?
        ensure
          line.delete(turn) && settled.broadcast
        end

        def take(allowance)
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
