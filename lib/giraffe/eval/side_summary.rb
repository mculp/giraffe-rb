# frozen_string_literal: true

module Giraffe
  module Eval
    # One arm's totals over the trials that produced a run.
    class SideSummary
      SUMS = %w[model_calls verify_attempts refusals].freeze
      MONEY = %w[settled_usd reserved_usd cost_usd].freeze

      def initialize(rows) = @rows = rows.select(&:compared?)

      def to_h
        counts.merge(totals).merge("median_wall_seconds" => median(rows.map(&:wall_seconds)))
      end

      private

      attr_reader :rows

      def counts
        passed = rows.count(&:passed)
        rate = rows.empty? ? 0.0 : (passed.to_f / rows.size).round(4)
        {"trials" => rows.size, "passed" => passed, "pass_rate" => rate}
      end

      def totals
        money = MONEY.to_h { |name| [name, rows.sum(0.0) { |row| row.public_send(name) }.round(8)] }
        money.merge(SUMS.to_h { |name| [name, rows.sum { |row| row.public_send(name) }] })
      end

      def median(values)
        sorted = values.sort
        return 0.0 if sorted.empty?
        ((sorted[(sorted.size - 1) / 2] + sorted[sorted.size / 2]) / 2.0).round(3)
      end
    end
  end
end
