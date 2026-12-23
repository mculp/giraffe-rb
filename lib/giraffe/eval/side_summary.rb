# frozen_string_literal: true

module Giraffe
  module Eval
    # One arm's totals over the trials that produced a run, including discrete step-compliance metrics.
    class SideSummary
      SUMS = %w[model_calls verify_attempts refusals].freeze
      MONEY = %w[settled_usd reserved_usd cost_usd].freeze

      def initialize(rows) = @rows = rows.select(&:compared?)

      def to_h
        counts.merge(compliance, totals, timing)
      end

      private

      attr_reader :rows

      def counts
        passed = rows.count(&:passed)
        rate = rows.empty? ? 0.0 : (passed.to_f / rows.size).round(4)
        {"trials" => rows.size, "passed" => passed, "pass_rate" => rate}
      end

      def compliance
        compliant = rows.count(&:cleanly_compliant)
        skipped_total = rows.sum(&:skipped_steps_count)
        {"cleanly_compliant" => compliant, "compliant_rate" => ratio(num: compliant, den: rows.size),
         "total_skipped_steps" => skipped_total, "avg_skipped_steps" => avg(num: skipped_total, den: rows.size),
         "most_skipped_steps" => top_skipped}
      end

      def totals
        money = MONEY.to_h { |name| [name, rows.sum(0.0) { |row| row.public_send(name) }.round(8)] }
        money.merge(cost_per_task(money["cost_usd"]), SUMS.to_h { |name| [name, rows.sum { |row| row.public_send(name) }] })
      end

      def cost_per_task(cost)
        passed = rows.count(&:passed)
        compliant = rows.count(&:cleanly_compliant)
        {"cost_per_passing_task" => passed.positive? ? (cost / passed).round(4) : nil,
         "cost_per_compliant_task" => compliant.positive? ? (cost / compliant).round(4) : nil}
      end

      def timing
        {"median_wall_seconds" => median(rows.map(&:wall_seconds)),
         "mean_model_calls" => avg(num: rows.sum(&:model_calls), den: rows.size)}
      end

      def top_skipped
        tally = rows.flat_map(&:skipped_steps).tally
        tally.sort_by { |step, count| [-count, step] }.first(5).map { |step, count| "#{step} (#{count})" }
      end

      def ratio(num:, den:) = den.zero? ? 0.0 : (num.to_f / den).round(4)
      def avg(num:, den:) = den.zero? ? 0.0 : (num.to_f / den).round(2)

      def median(values)
        sorted = values.sort
        return 0.0 if sorted.empty?
        ((sorted[(sorted.size - 1) / 2] + sorted[sorted.size / 2]) / 2.0).round(3)
      end
    end
  end
end
