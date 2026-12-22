# frozen_string_literal: true

require_relative "tool_result"

module Giraffe
  class Observer
    # The tool attempts of a run that have stored outputs, and their place on the graph's nodes.
    class ToolResults
      def initialize(run)
        @run = run
      end

      # A node carries a report only for an attempt that still stands, so only those are listed.
      def annotate(nodes)
        nodes.map { |node| node["report"] ? with_result(node) : node }
      end

      def find(artifact_id)
        tool_nodes.keys.filter_map { |id| result(id) }.find { |found| found.id == artifact_id }
      end

      private

      attr_reader :run

      def with_result(node)
        found = result(node["id"])
        return node unless found
        node.merge({"artifacts" => node["artifacts"] + [found.listing], "selector" => found.selector}.compact)
      end

      def result(node_id)
        node = tool_nodes[node_id]
        record = run.state.dig("runtime", "workflow_progress", node_id)
        ToolResult.new(run, record: record, tool: node["tool"]) if node && stored?(record)
      end

      def stored?(record) = record.is_a?(Hash) && (record.key?("outputs") || record.key?("outputs_ref"))

      def tool_nodes
        @tool_nodes ||= Array(run.workflow&.dig("nodes")).select { |node| node["kind"] == "tool" }.to_h { |node| [node["id"], node] }
      end
    end
  end
end
