# frozen_string_literal: true

require_relative "side_summary"

module Giraffe
  module Eval
    # Arm A against arm B, over the tasks both of them produced a run for: more passes wins, then less spend, then a shorter
    # median wall time.
    class Comparison
      # A field, whether more of it is better, and how to say so.
      ORDER = [["passed", 1, "more tasks passed"], ["cost_usd", -1, "same passes, less spend"],
               ["median_wall_seconds", -1, "same passes and spend, shorter median wall time"]].freeze

      def initialize(rows) = @rows = rows

      def to_h
        a, b = %w[a b].map { |side| SideSummary.new(paired(side)).to_h }
        {"paired_tasks" => a["trials"], "delta_b_minus_a" => delta(a: a, b: b)}.merge(verdict(a: a, b: b))
      end

      private

      attr_reader :rows

      def paired(side)
        both = rows.select(&:compared?).group_by(&:task_id).select { |_id, pair| pair.size == 2 }.keys
        rows.select { |row| row.side == side && both.include?(row.task_id) }
      end

      def delta(a:, b:)
        %w[pass_rate settled_usd cost_usd median_wall_seconds].to_h { |name| [name, (b[name] - a[name]).round(6)] }
      end

      def verdict(a:, b:)
        return {"winner" => "none", "reason" => "no task ran under both arms"} if a["trials"].zero?
        field, better, reason = ORDER.find { |name, _better, _reason| a[name] != b[name] }
        field ? {"winner" => (b[field] <=> a[field]) == better ? "b" : "a", "reason" => reason} : {"winner" => "tie", "reason" => "no measured difference"}
      end
    end
  end
end
