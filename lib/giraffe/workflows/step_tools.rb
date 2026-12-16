# frozen_string_literal: true

require_relative "../errors"
require_relative "../requirements"
require_relative "contract"
require_relative "tool_selection"

module Giraffe
  module Workflows
    # Runs read-only registered tools (GIR-72) declared on an existing node (e.g. PLAN or DESC-SYNC).
    # Tools are verified against the pinned workflow_tools snapshot and fail closed on error or invalid output.
    class StepTools
      def initialize(context:, node:)
        @context, @node = context, node
        @labels = Array(context.run.workflow&.dig("settings", node, "tools"))
      end

      def run
        return [{}, []] if labels.empty?
        outputs, rows = {}, []
        labels.each { |label| outputs[label], rows = run_one(label, rows: rows) }
        [outputs, rows]
      end

      private

      attr_reader :context, :node, :labels

      def run_one(label, rows:)
        tool = verified_tool!(label)
        result = context.git.read_only(context.worktree) { context.checks.run_tool(context.worktree, tool: tool) }
        check_result!(label, tool: tool, result: result, rows: rows)
        [result["outputs"], rows + [met_row(label, tool: tool)]]
      end

      def check_result!(label, tool:, result:, rows:)
        block!(label, rows: rows, reason: "Tool did not complete (#{result['status']})") unless result["status"] == "ok"
        return unless Array(tool["outputs"]).include?("pass") && result.dig("outputs", "pass") != true
        block!(label, rows: rows, reason: ToolReport.blocked(label, outputs: result["outputs"]))
      end

      def verified_tool!(label)
        live = context.run.config["workflow_tools"].then { |tools| tools.is_a?(Hash) ? tools[label] : nil }
        pinned = context.run.state.dig("config", "workflow_tools", label)
        block!(label, rows: [], reason: "Registered tool changed or is missing since launch") unless live && pinned && live == pinned
        block!(label, rows: [], reason: "Write-capable tool refused on read-only step") if live.dig("capabilities", "writes") == true
        live
      end

      def met_row(label, tool:)
        Requirements.row("Registered tool #{label} completed", met: true, reason: "v#{tool['version']} exited ok")
      end

      def block!(label, rows:, reason:)
        context.record_requirements(rows + [Requirements.row("Registered tool #{label} completed", met: false, reason: reason)])
        raise Error, "#{node} tool #{label}: #{reason}"
      end
    end
  end
end
