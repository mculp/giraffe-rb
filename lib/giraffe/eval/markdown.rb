# frozen_string_literal: true

require_relative "markdown_table"

module Giraffe
  module Eval
    # scorecard.md, from the same data as scorecard.json.
    class Markdown
      METRICS = [["Passed", "passed"], ["Pass rate", "pass_rate"], ["Settled USD", "settled_usd"],
                 ["Reserved USD", "reserved_usd"], ["Median wall (s)", "median_wall_seconds"],
                 ["Model calls", "model_calls"], ["VERIFY attempts", "verify_attempts"], ["Refusals", "refusals"]].freeze
      TRIAL = %w[task_id side passed status settled_usd reserved_usd model_calls wall_seconds verify_attempts refusals error].freeze
      CHECK = %w[task_id base_sha base_resolves solution_resolves tests_exist base_passed solution_passed verified].freeze

      def initialize(data) = @data = data

      def render = "#{[title, *(data['mode'] == 'live' ? live : dry)].join("\n\n")}\n"

      private

      attr_reader :data

      def title
        arms = %w[a b].map { |side| "- Arm #{side.upcase}: `#{data.dig('arms', side, 'name')}`" }
        "# Giraffe A/B eval scorecard (#{data['mode']})\n\nSuite `#{data['suite']}`, #{data['generated_at']}\n\n#{arms.join("\n")}"
      end

      def dry
        outcome = data["verified"] ? "Every pin verified." : "**Some pins failed.**"
        ["#{outcome} No model was called.", MarkdownTable.of(CHECK, rows: data["checks"])]
      end

      def live
        verdict = data["comparison"]
        ["**Winner: #{verdict['winner']}** (#{verdict['reason']}; #{verdict['paired_tasks']} paired tasks, one sample each)",
         comparison_table, "## Trials", MarkdownTable.of(TRIAL, rows: data["rows"])]
      end

      def comparison_table
        rows = METRICS.map { |label, key| metric(label, key: key) }
        MarkdownTable.of(["Metric", "Arm A", "Arm B", "Delta (B - A)"], rows: rows)
      end

      def metric(label, key:)
        a, b = %w[a b].map { |side| data.dig("summary", side, key) }
        {"Metric" => label, "Arm A" => a, "Arm B" => b, "Delta (B - A)" => (b - a).round(6)}
      end
    end
  end
end
