# frozen_string_literal: true

require_relative "shell_edit_detector"

module Giraffe
  module Eval
    # Parses Codex exec --json events into usage metrics and chronological command/edit trace entries.
    class CodexStreamParser
      def initialize(events, spec:)
        @events, @spec = events, spec
      end

      def metrics
        cost = total_cost
        known = cost.is_a?(Numeric) && cost >= 0
        {status: status, settled_usd: known ? cost.to_f.round(8) : 0.0, reserved_usd: known ? 0.0 : spec.allowance,
         model_calls: turns, refusals: 0, verify_attempts: 0, error: error_message, usage: usage_totals}
      end

      def trace
        events.each_with_object([]) { |event, out| collect(event, out: out) }
      end

      private

      attr_reader :events, :spec

      def turns = events.count { |event| event["type"] == "turn.completed" }
      def failed? = events.any? { |event| %w[turn.failed error].include?(event["type"]) }

      def status
        return "failed" if failed?
        turns.positive? ? "completed" : "not_started"
      end

      def total_cost
        rows = events.filter_map { |event| event.fetch("total_cost_usd") { event["cost_usd"] } }
        rows.sum if rows.any? && rows.all?(Numeric)
      end

      def error_message
        row = events.reverse.find { |event| %w[turn.failed error].include?(event["type"]) }
        row&.dig("error", "message") || row&.dig("message")
      end

      def usage_totals
        totals = Hash.new(0)
        events.select { |event| event["type"] == "turn.completed" }.each { |event| add_usage(event, totals: totals) }
        totals
      end

      def add_usage(event, totals:)
        event.fetch("usage", {}).each { |key, value| totals[key] += value if value.is_a?(Numeric) }
      end

      def collect(event, out:)
        return unless event["type"] == "item.completed" && event["item"].is_a?(Hash)
        item = event["item"]
        return record_command(item, out: out) if item["type"] == "command_execution"
        record_change(item, out: out) if item["type"] == "file_change"
      end

      def record_command(item, out:)
        output = item["aggregated_output"].to_s
        has_test_output = ShellEditDetector::TEST_OUTPUT.match?(output)
        command = ShellEditDetector.localize(item["command"], repo_dir: spec.repo_dir)
        ShellEditDetector.append_command(command, out: out, exit_code: item["exit_code"], test_output: has_test_output)
      end

      def record_change(item, out:)
        paths = Array(item["changes"]).filter_map { |row| change_path(row) }
        out << {kind: :edit, paths: paths} if paths.any?
      end

      def change_path(row)
        ShellEditDetector.relative(row["path"], repo_dir: spec.repo_dir) if row.is_a?(Hash) && row["path"]
      end
    end
  end
end
