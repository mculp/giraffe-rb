# frozen_string_literal: true

require_relative "../build_interruptions"

module Giraffe
  class Model
    # What one call may use: its share of the run's budget, and its turns.
    module Allowance
      private

      # The most one call may spend, when what is left is split into this many shares.
      def budget(share: 1)
        raise Error, "run budget exhausted; unresolved calls retain their reserved cost" unless budget_left > 0.001
        [*budget_caps, budget_left / share].min
      end

      def budget_left = run.config["run_budget_usd"] - ledger.spent
      def budget_caps = [options&.dig("budget"), run.config["call_budget_usd"]].compact

      # Extra turns recorded for this writable unit, read from run state; the pinned config and earlier calls stay as they were.
      def granted_turns(request)
        return unless request.writable
        grant = run.state.dig("runtime", BuildInterruptions::TURN_GRANTS, request.batch_key)
        grant&.fetch("amount")
      end

      def effective_turns(extra) = [Integer(run.config["max_turns"]) + extra, MAX_TURNS].min
    end
  end
end
