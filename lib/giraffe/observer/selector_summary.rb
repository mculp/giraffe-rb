# frozen_string_literal: true

require_relative "tool_blob"
require_relative "tool_results"
require_relative "../workflows/progress"

module Giraffe
  class Observer
    # What a listing says about a run's test selection: counts and a short reason, never the selected paths. It uses the
    # last current selector in workflow order. Journals are read only for a run whose selector has recorded an attempt.
    class SelectorSummary
      MAX_JOURNAL_BYTES = 4 * PrGraph::ContentScan::MAX_BYTES
      MAX_REASON = 200

      # Every test the tool selected, including those a bounded preview leaves out.
      def self.total(selector) = selector.dig("truncated", "outputs.tests") || selector.fetch("tests").size

      def initialize(run)
        @run = run
      end

      def to_h
        attempted.reverse_each do |node|
          selector = selector_of(node)
          return summary(selector, ran: ran_count(node["id"])) if selector
        end
        nil
      end

      private

      attr_reader :run

      def summary(selector, ran:)
        shown, total = selector.fetch("tests").size, self.class.total(selector)
        selector.slice("role", "tool", "fallback")
                .merge("selected_count" => shown, "total_count" => total, "truncated" => total > shown,
                       "reason" => reason(selector["reason"]), "ran_count" => ran).compact
      end

      # ToolContent has already removed secrets and host paths, so cutting the text here cannot split one.
      def reason(text)
        line = text.to_s.split.join(" ")
        return if line.empty?
        line.size > MAX_REASON ? "#{line[0, MAX_REASON - 1]}…" : line
      end

      # How many tests the step that read this selection and finished last says it ran. Steps can finish in another order
      # than the plan lists them. A record fills in a list its tool did not give, so that list only marks the step as
      # finished, and the count comes from the tool's stored output.
      def ran_count(id)
        finished = consumers(id).filter_map { |node| progress.current(node) }.select { |record| record.dig("selection", "ran") }
        last = finished.max_by { |record| record["finished_at"].to_s }
        ran = ToolBlob.new(run.directory, record: last).outputs.to_h["ran"] if last
        ran.size if ran.is_a?(Array) && ran.all?(String)
      end

      def consumers(id)
        nodes.select { |node| node.fetch("inputs", {}).values.any? { |binding| binding.dig("from", "node") == id } }
      end

      def selector_of(node)
        row = {"id" => node["id"], "artifacts" => [], "report" => progress.current(node)}
        results.annotate([row]).first["selector"]
      end

      def attempted
        recorded = run.state.dig("runtime", "workflow_progress").to_h
        nodes.select { |node| recorded.key?(node["id"]) && tools.dig(node["tool"], "role") == "selector" }
      end

      def nodes = @nodes ||= Array(run.workflow&.dig("steps")).filter_map { |id| tool_nodes[id] }
      def tool_nodes = @tool_nodes ||= Array(run.workflow["nodes"]).select { |node| node["kind"] == "tool" }.to_h { |node| [node["id"], node] }
      def tools = run.state.dig("config", "workflow_tools").to_h
      def results = @results ||= ToolResults.new(run)
      def progress = @progress ||= Workflows::Progress.new(state: run.state, graph: graph)
      def graph = PrGraph::Coordinator::RecordedGraph.new(run.path, max_bytes: MAX_JOURNAL_BYTES).to_h
    end
  end
end
