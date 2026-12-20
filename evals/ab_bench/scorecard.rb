# frozen_string_literal: true

module GiraffeAbBench
  # Aggregates structured JSONL trial rows into per-arm and per-axis empirical summaries.
  class Scorecard
    AXES = {
      "review" => %w[self_introspection adversarial_review],
      "research" => %w[inline_research cheap_research]
    }.freeze

    def initialize(tasks:, rows:)
      @tasks, @rows = tasks, rows
    end

    def summary
      {"task_count" => tasks.size, "arms" => arm_summaries, "axes" => axis_comparisons, "runs" => rows}
    end

    private

    attr_reader :tasks, :rows

    def arm_summaries
      rows.group_by { |row| row.fetch("arm") }.transform_values { |items| summarize_arm(items) }
    end

    def axis_comparisons
      AXES.transform_values { |pair| pair.to_h { |arm| [arm, summarize_arm(rows_for_arm(arm))] } }
    end

    def rows_for_arm(arm)
      rows.select { |row| row["arm"] == arm }
    end

    def summarize_arm(items)
      return empty_summary if items.empty?
      passed = items.count { |row| row["passed"] }
      wall = items.sum { |row| row["wall_seconds"].to_f }
      build_arm_hash(items: items, passed: passed, wall: wall)
    end

    def build_arm_hash(items:, passed:, wall:)
      {"runs" => items.size, "passed" => passed, "pass_rate" => (passed.to_f / items.size).round(4),
       "total_wall_seconds" => wall.round(2), "avg_wall_seconds" => (wall / items.size).round(2)}
        .merge(token_and_cost_totals(items))
    end

    def token_and_cost_totals(items)
      {"model_calls" => sum_int(items: items, key: "model_calls"), "input_tokens" => sum_int(items: items, key: "input_tokens"),
       "output_tokens" => sum_int(items: items, key: "output_tokens"),
       "estimated_cost_usd" => items.sum { |row| row["estimated_cost_usd"].to_f }.round(4),
       "model_ids" => items.flat_map { |row| Array(row["model_ids"]) }.uniq,
       "failures" => items.reject { |row| row["passed"] }.map { |row| failure_note(row) }}
    end

    def sum_int(items:, key:) = items.sum { |row| row[key].to_i }

    def empty_summary
      {"runs" => 0, "passed" => 0, "pass_rate" => 0.0, "total_wall_seconds" => 0.0, "avg_wall_seconds" => 0.0,
       "model_calls" => 0, "input_tokens" => 0, "output_tokens" => 0, "estimated_cost_usd" => 0.0,
       "model_ids" => [], "failures" => []}
    end

    def failure_note(row)
      reason = row["error"].nil? ? "#{row['failures']} test failures" : row["error"]
      "#{row['task_id']}: #{reason}"
    end
  end
end
