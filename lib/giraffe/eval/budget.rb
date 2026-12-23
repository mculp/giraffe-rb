# frozen_string_literal: true

module Giraffe
  module Eval
    # The bench's spending cap across every trial. Held reservations count as spent.
    class Budget
      FLOOR = 0.05

      attr_reader :cap, :spent

      def initialize(cap)
        @cap, @spent = cap.to_f, 0.0
      end

      # The most the next trial of +task+ may spend, or nil when too little is left to start one.
      def allowance(task)
        amount = [task.max_cost_usd.to_f, cap - spent].min
        amount if amount >= FLOOR
      end

      def charge(amount) = @spent = (spent + amount).round(8)
    end
  end
end
