# frozen_string_literal: true

module Giraffe
  module Eval
    module Lifecycle
      # The bench's spending cap. A trial's whole allowance is held from its start, so trials that run side by side cannot
      # spend more than the cap between them.
      class Purse
        def initialize(cap)
          @left, @lock = cap.to_f, Mutex.new
        end

        # Yields the allowance and then keeps only what was spent of it. Answers nil when too little is left to start.
        def spend(allowance)
          return unless change(-allowance)
          spent = allowance
          yield(allowance).tap { |row| spent = row.fetch("cost_usd") }
        ensure
          change(allowance - spent) if spent
        end

        private

        attr_reader :lock, :left

        def change(amount)
          lock.synchronize { (@left = (left + amount).round(8)) unless (left + amount).negative? }
        end
      end
    end
  end
end
