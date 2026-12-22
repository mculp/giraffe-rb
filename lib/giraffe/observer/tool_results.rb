# frozen_string_literal: true

require_relative "tool_result"

module Giraffe
  class Observer
    # The tool attempts of a run that have stored outputs, and their place on the graph's nodes.
    class ToolResults
      DEGRADED = %w[selection_invalid selection_unavailable].freeze

      def initialize(run)
        @run = run
      end

      # A node carries a report only for an attempt that still stands, so only those are listed.
      def annotate(nodes)
        nodes.map { |node| node["report"] ? with_result(node) : node }
      end

      # An ID also names an earlier attempt the node still retains, so it keeps working after a repair.
      def find(artifact_id)
        tool_nodes.each_key do |node_id|
          record = attempts(node_id).find { |row| row["attempt_id"] == artifact_id }
          return result(node_id, record: record) if record
        end
        nil
      end

      private

      attr_reader :run

      def with_result(node)
        found = tool_nodes.key?(node["id"]) && current(node["id"])
        return node unless found
        node.merge({"artifacts" => node["artifacts"] + [found.listing], "selector" => found.selector}.compact)
      end

      def current(node_id)
        record = progress(node_id)
        result(node_id, record: record) if stored?(record)
      end

      def progress(node_id) = run.state.dig("runtime", "workflow_progress", node_id)

      def attempts(node_id)
        latest = progress(node_id)
        return [] unless latest.is_a?(Hash)
        [latest, *latest["history"]].map { |row| restored(row) }.select { |row| stored?(row) }
      end

      # History compaction drops inline outputs. A degraded selector's were empty, so its attempt can be rebuilt.
      def restored(row)
        degraded = row.is_a?(Hash) && !stored?(row) && DEGRADED.include?(row["reason_code"])
        degraded ? row.merge("outputs" => {}) : row
      end

      def result(node_id, record:) = ToolResult.new(run, record: record, tool: tool_nodes[node_id]["tool"], ports: ports(node_id))

      def stored?(record) = record.is_a?(Hash) && (record.key?("outputs") || record.key?("outputs_ref"))

      def ports(node_id)
        links = tool_nodes.values.flat_map { |node| node.fetch("inputs", {}).values.filter_map { |binding| binding["from"] } }
        links.select { |from| from["node"] == node_id }.map { |from| from["output"] }.uniq
      end

      def tool_nodes
        @tool_nodes ||= Array(run.workflow&.dig("nodes")).select { |node| node["kind"] == "tool" }.to_h { |node| [node["id"], node] }
      end
    end
  end
end
