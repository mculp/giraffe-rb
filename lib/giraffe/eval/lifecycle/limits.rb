# frozen_string_literal: true

module Giraffe
  module Eval
    module Lifecycle
      # What one trial may spend and how many seconds it may take, whichever arm it is.
      Limits = Data.define(:budget, :timeout) do
        const_set(:CALL_USD, 3.0)

        def apply(settings)
          settings.merge("run_budget_usd" => budget, "call_budget_usd" => [budget, self.class::CALL_USD].min, "max_run_seconds" => timeout)
        end
      end
    end
  end
end
