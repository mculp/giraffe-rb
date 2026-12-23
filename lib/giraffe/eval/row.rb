# frozen_string_literal: true

module Giraffe
  module Eval
    # What one (task, arm) trial came to.
    Row = Data.define(:task_id, :side, :arm, :passed, :status, :settled_usd, :reserved_usd, :model_calls,
                      :wall_seconds, :verify_attempts, :refusals, :error) do
      const_set(:EMPTY, {passed: false, status: "not_started", settled_usd: 0.0, reserved_usd: 0.0, model_calls: 0,
                         wall_seconds: 0.0, verify_attempts: 0, refusals: 0, error: nil}.freeze)

      def self.build(**fields) = new(**self::EMPTY, **fields)

      def cost_usd = (settled_usd + reserved_usd).round(8)
      # Whether this says anything about the arm: a trial that never produced a run does not.
      def compared? = !%w[skipped_budget not_started error].include?(status)
    end
  end
end
