# frozen_string_literal: true

require_relative "../runners/claude_usage"
require_relative "shell_edit_detector"

module Giraffe
  module Eval
    # Parses Claude stream-json events into usage metrics and chronological command/edit trace entries.
    class ClaudeStreamParser
      BASH_TOOLS = %w[Bash Shell bash].freeze
      EDIT_TOOLS = %w[Edit Write MultiEdit NotebookEdit].freeze

      def initialize(events, spec:)
        @events, @spec = events, spec
      end

      def metrics
        doc = result_event
        return unknown_metrics unless doc
        build_metrics(doc, usage: Runners::ClaudeUsage.new(doc, model: spec.model).to_h)
      end

      def trace
        pending = {}
        events.each_with_object([]) { |event, out| collect(event, state: {pending: pending, out: out}) }
      end

      private

      attr_reader :events, :spec

      def result_event = events.reverse.find { |event| event["type"] == "result" }
      def assistant_turns = events.count { |event| event["type"] == "assistant" }
      def status_of(doc) = doc["subtype"] == "success" && !doc["is_error"] ? "completed" : "failed"
      def error_of(doc) = doc["is_error"] ? doc.fetch("result") { doc.fetch("subtype", "error") }.to_s : nil

      def build_metrics(doc, usage:)
        cost = usage["cost_usd"]
        known = cost.is_a?(Numeric) && cost >= 0
        {status: status_of(doc), settled_usd: known ? cost.to_f.round(8) : 0.0, reserved_usd: known ? 0.0 : spec.allowance,
         model_calls: [usage["turns"].to_i, assistant_turns].max, refusals: 0, verify_attempts: 0,
         error: error_of(doc), usage: usage}
      end

      def unknown_metrics
        {status: assistant_turns.positive? ? "incomplete" : "not_started", settled_usd: 0.0,
         reserved_usd: spec.allowance, model_calls: assistant_turns, refusals: 0, verify_attempts: 0, error: nil, usage: {}}
      end

      def collect(event, state:)
        Array(event.dig("message", "content")).each do |block|
          record_block(block, state: state) if block.is_a?(Hash)
        end
      end

      def record_block(block, state:)
        return record_use(block, state: state) if block["type"] == "tool_use"
        record_result(block, pending: state[:pending]) if block["type"] == "tool_result"
      end

      def record_use(block, state:)
        input = block["input"].is_a?(Hash) ? block["input"] : {}
        return record_edit(input, out: state[:out]) if EDIT_TOOLS.include?(block["name"].to_s)
        record_bash(block["id"], command: input["command"].to_s, state: state) if BASH_TOOLS.include?(block["name"].to_s)
      end

      def record_edit(input, out:)
        raw = input.fetch("file_path") { input.fetch("path") { input["notebook_path"] } }
        out << {kind: :edit, paths: [ShellEditDetector.relative(raw, repo_dir: spec.repo_dir)]} if raw
      end

      def record_bash(id, command:, state:)
        entry = {kind: :command, command: command, exit_code: nil}
        state[:out] << entry
        state[:pending][id] = entry if id
        paths = ShellEditDetector.paths(command)
        state[:out] << {kind: :edit, paths: paths} if paths.any?
      end

      def record_result(block, pending:)
        entry = pending[block["tool_use_id"]]
        entry[:exit_code] = infer_exit(block) if entry
      end

      def infer_exit(block)
        return 1 if block["is_error"]
        text = extract_text(block["content"])
        return 1 if text.match?(/\b(?:[1-9]\d*)\s+(?:failures?|errors?)\b/i)
        explicit = text.match(/Exit code\s+(\d+)/i)
        explicit ? explicit[1].to_i : 0
      end

      def extract_text(content)
        return content if content.is_a?(String)
        Array(content).filter_map { |item| item["text"] if item.is_a?(Hash) }.join("\n")
      end
    end
  end
end
