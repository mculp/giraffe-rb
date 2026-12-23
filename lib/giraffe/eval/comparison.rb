# frozen_string_literal: true

require_relative "side_summary"

module Giraffe
  module Eval
    # Arm A against arm B over paired tasks: reports both the raw pass winner and the discrete step-compliance winner.
    class Comparison
      # A field, whether more of it is better, and how to say so.
      ORDER = [["passed", 1, "more tasks passed"], ["cost_usd", -1, "same passes, less spend"],
               ["median_wall_seconds", -1, "same passes and spend, shorter median wall time"]].freeze
      COMPLIANCE_ORDER = [["cleanly_compliant", 1, "more cleanly compliant tasks"],
                          ["total_skipped_steps", -1, "same compliant tasks, fewer skipped steps"],
                          ["cost_usd", -1, "same compliance, less spend"]].freeze

      def initialize(rows) = @rows = rows

      def to_h
        a, b = %w[a b].map { |side| SideSummary.new(paired(side)).to_h }
        {"paired_tasks" => a["trials"], "delta_b_minus_a" => delta(a: a, b: b)}
          .merge(verdict(a: a, b: b), compliance_verdict(a: a, b: b))
      end

      private

      attr_reader :rows

      def paired(side)
        both = rows.select(&:compared?).group_by(&:task_id).select { |_id, pair| pair.size == 2 }.keys
        rows.select { |row| row.side == side && both.include?(row.task_id) }
      end

      def delta(a:, b:)
        %w[pass_rate compliant_rate total_skipped_steps avg_skipped_steps settled_usd cost_usd median_wall_seconds mean_model_calls]
          .to_h { |name| [name, (b[name] - a[name]).round(6)] }
      end

      def verdict(a:, b:)
        return {"winner" => "none", "reason" => "no task ran under both arms"} if a["trials"].zero?
        decide(a: a, b: b, order: ORDER)
      end

      def compliance_verdict(a:, b:)
        return {"compliance_winner" => "none", "compliance_reason" => "no task ran under both arms", "compliance_note" => nil} if a["trials"].zero?
        result = decide(a: a, b: b, order: COMPLIANCE_ORDER)
        {"compliance_winner" => result["winner"], "compliance_reason" => result["reason"],
         "compliance_note" => compliance_note(a: a, b: b)}
      end

      def decide(a:, b:, order:)
        field, better, reason = order.find { |name, _better, _reason| a[name] != b[name] }
        return {"winner" => "tie", "reason" => "no measured difference"} unless field
        {"winner" => (b[field] <=> a[field]) == better ? "b" : "a", "reason" => reason}
      end

      def compliance_note(a:, b:)
        notes = []
        notes << shortcut_note(label: "Arm A", summary: a) if a["passed"] > a["cleanly_compliant"]
        notes << shortcut_note(label: "Arm B", summary: b) if b["passed"] > b["cleanly_compliant"]
        notes.empty? ? nil : notes.join("; ")
      end

      def shortcut_note(label:, summary:)
        diff = summary["passed"] - summary["cleanly_compliant"]
        "#{label} passed #{diff} held-out task(s) while skipping compliance steps"
      end
    end
  end
end
