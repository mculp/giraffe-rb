# frozen_string_literal: true

require_relative "markdown_table"

module Giraffe
  module Eval
    # scorecard.md, from the same data as scorecard.json.
    class Markdown
      THESIS = "Discrete-step factory benchmark: measures both held-out pass rate and whether each arm followed every discrete step without skipping verification, lint, Sandi, or scope hygiene."
      METRICS = [["Held-out pass rate", "pass_rate"], ["Passed", "passed"],
                 ["Cleanly compliant", "cleanly_compliant"], ["Compliant rate", "compliant_rate"],
                 ["Total skipped steps", "total_skipped_steps"], ["Avg skipped / task", "avg_skipped_steps"],
                 ["Total USD", "cost_usd"], ["Cost / passing task", "cost_per_passing_task"],
                 ["Cost / compliant task", "cost_per_compliant_task"],
                 ["Settled USD", "settled_usd"], ["Reserved USD", "reserved_usd"],
                 ["Median wall (s)", "median_wall_seconds"], ["Mean calls/turns", "mean_model_calls"],
                 ["Model calls", "model_calls"], ["VERIFY attempts", "verify_attempts"], ["Refusals", "refusals"]].freeze
      TRIAL_COLS = %w[Task Arm Passed Compliant Skipped Repro Post-Test RuboCop Sandi Scope Status Cost\ USD Calls/Turns Wall(s)].freeze
      CHECK = %w[task_id base_sha base_resolves solution_resolves tests_exist base_tests solution_tests verified].freeze

      def initialize(data) = @data = data

      def render = "#{[title, *(data['mode'] == 'live' ? live : dry)].join("\n\n")}\n"

      private

      attr_reader :data

      def title
        arms = %w[a b].map { |side| "- Arm #{side.upcase}: `#{data.dig('arms', side, 'name')}` (#{data.dig('arms', side, 'mode') || 'giraffe'})" }
        "# Giraffe A/B eval scorecard (#{data['mode']})\n\n> #{THESIS}\n\nSuite `#{data['suite']}`, #{data['generated_at']}\n\n#{arms.join("\n")}"
      end

      def dry
        outcome = data["verified"] ? "Every pin verified." : "**Some pins failed.**"
        ["#{outcome} No model was called.", MarkdownTable.of(CHECK, rows: data["checks"])]
      end

      def live
        [verdict_block, comparison_table, skipped_summary, "## Trials", MarkdownTable.of(TRIAL_COLS, rows: trial_rows)]
      end

      def verdict_block
        v = data["comparison"]
        lines = ["**Winner: #{v['winner']}** (#{v['reason']}; #{v['paired_tasks']} paired tasks, one sample each)"]
        lines << "**Step-compliance winner: #{v['compliance_winner']}** (#{v['compliance_reason']})" if v["compliance_winner"]
        lines << "_Note: #{v['compliance_note']}_" if v["compliance_note"]
        lines.join("\n\n")
      end

      def comparison_table
        rows = METRICS.map { |label, key| metric(label, key: key) }
        MarkdownTable.of(["Metric", "Arm A", "Arm B", "Delta (B - A)"], rows: rows)
      end

      def skipped_summary
        a, b = %w[a b].map { |side| format_list(data.dig("summary", side, "most_skipped_steps")) }
        "Most skipped steps — Arm A: #{a} | Arm B: #{b}"
      end

      def metric(label, key:)
        a, b = %w[a b].map { |side| data.dig("summary", side, key) }
        delta = a.is_a?(Numeric) && b.is_a?(Numeric) ? (b - a).round(6) : nil
        {"Metric" => label, "Arm A" => display_metric(value: a, key: key), "Arm B" => display_metric(value: b, key: key), "Delta (B - A)" => delta}
      end

      def display_metric(value:, key:)
        return "N/A" if value.nil? && key.start_with?("cost_per_")
        value
      end

      def trial_rows = data["rows"].map { |row| format_trial(row) }
      def format_trial(row) = outcome_cells(row).merge(step_cells(row), run_cells(row))

      def outcome_cells(row)
        {"Task" => row["task_id"], "Arm" => "#{row['side']}:#{row['arm']}",
         "Passed" => yes_no(row["passed"]), "Compliant" => yes_no(row["cleanly_compliant"]),
         "Skipped" => skipped_cell(row)}
      end

      def step_cells(row)
        {"Repro" => yes_no(row["reproduced_before_fix"]), "Post-Test" => yes_no(row["ran_tests_after_final_edit"]),
         "RuboCop" => lint_cell(clean: row["rubocop_clean"], offenses: row["rubocop_offenses"]),
         "Sandi" => lint_cell(clean: row["sandi_clean"], offenses: row["sandi_offenses"]), "Scope" => yes_no(row["scope_clean"])}
      end

      def run_cells(row)
        {"Status" => row["status"], "Cost USD" => row["cost_usd"],
         "Calls/Turns" => row["model_calls"], "Wall(s)" => row["wall_seconds"]}
      end

      def skipped_cell(row)
        steps = Array(row["skipped_steps"])
        steps.empty? ? "0" : "#{steps.size} (#{steps.join(', ')})"
      end

      def lint_cell(clean:, offenses:)
        return "clean" if clean
        offenses.to_i >= 0 ? "#{offenses} off." : "err"
      end

      def format_list(list)
        Array(list).empty? ? "none" : list.join(", ")
      end

      def yes_no(flag) = flag ? "yes" : "no"
    end
  end
end
