# frozen_string_literal: true

require "json"
require_relative "contract"
require_relative "tool_selection"

module Giraffe
  module Workflows
    # A tool node stops with the attempt record as it stood, so the gate can keep the evidence.
    class ToolBlocked < Error
      attr_reader :record

      def initialize(message, record)
        super(message)
        @record = record
      end
    end

    # Runs a registered tool on the clean candidate. Its argv is repository configuration; a panel or model only
    # chose the label and declared inputs. Linked inputs narrow a test node, never the required checks, which run
    # for every node that reads a linked selection. A node with no linked input runs no required checks of its
    # own, because the pipeline runs them for the candidate anyway.
    class ToolNode
      def initialize(run, node, progress, context)
        @run, @node, @progress, @context = run, node, progress, context
      end

      # Returns the summary and the attempt record to save.
      def call(record)
        @record = record
        [perform, @record]
      end

      private

      def perform
        verify_pin!
        required_checks unless links.empty?
        return unusable("tool_unavailable", "The registered tool is missing.") unless registered
        execute
      end

      def execute
        inputs, selection = plan_inputs
        remember("tool_version" => registered["version"], "resolved_inputs" => inputs, "selection" => selection)
        result = run_tool(inputs)
        result["status"] == "ok" ? conclude(result["outputs"], selection) : failed_run(result, selection)
      end

      def plan_inputs
        chosen, selection = links.empty? ? [{}, nil] : selector.resolve(links)
        [literal_inputs.merge(chosen), selection]
      end

      def conclude(outputs, selection)
        selection &&= selector.finish(selection, outputs)
        remember("outputs" => outputs, "selection" => selection)
        block_on_report(outputs)
        ToolSelection.summary(selection)
      end

      # A tool that reports `pass: false` (Sandi) blocks like a failed check and keeps its evidence in the record.
      def block_on_report(outputs)
        return unless Array(registered["outputs"]).include?("pass")
        return if outputs["pass"] == true
        remember("evidence" => outputs.slice("counts", "regressed", "excerpt"))
        block(ToolReport.blocked(@node["tool"], outputs))
      end

      def failed_run(result, selection)
        context = selection && selection["reason_code"] ? " after #{selection['reason_code']}, the full test set could not run" : ""
        unusable(result["status"] == "invalid" ? "output_invalid" : "tool_unavailable", "The tool did not complete (#{result['status']})#{context}.")
      end

      # The tool version and inputs were pinned at launch; a different registered tool is refused, not substituted.
      def verify_pin!
        pinned = @run.state.dig("config", "workflow_tools", @node["tool"])
        return if registered && pinned && registered == pinned
        block("tool_changed: the registered tool differs from the version and inputs pinned at launch")
      end

      def run_tool(inputs)
        args = inputs.map { |name, value| "--#{name}=#{value.is_a?(String) ? value : JSON.generate(value)}" }
        definition = registered.merge("argv" => registered["argv"] + args)
        result = @context.git.read_only(@context.worktree) { @context.checks.run_tool(@context.worktree, definition) }
        note(result)
      end

      # The required checks run whatever a selector chose, and a red one stops the gate.
      def required_checks
        commands = Array(@run.config["checks"]) + Array(@run.config["lint"])
        results = ToolReport.required_checks(@run.config, @context.read_only_checks(commands))
        remember("required_checks" => results)
        block("required_checks_failed: a required check exited nonzero") unless results.all? { |row| row["exit_code"].zero? }
      end

      # A selector that others read completes with a reason code, so they fall back to the full set. Any other
      # tool, including a test node that cannot run its full set, stops the gate with the reason.
      def unusable(code, message)
        block("#{code}: #{message}") unless feeds_others?
        remember("outputs" => {}, "reason_code" => code == "output_invalid" ? "selection_invalid" : "selection_unavailable")
        "Unavailable (#{@record['reason_code']}); dependants run the full test set"
      end

      def feeds_others?
        @run.state.dig("config", "workflow_snapshot", "nodes").to_a.any? do |row|
          row.fetch("inputs", {}).values.any? { |binding| binding.dig("from", "node") == @node["id"] }
        end
      end

      def selector = ToolSelection.new(@run, @progress, @record["candidate_sha"], @context.worktree)

      def links = @node.fetch("inputs", {}).select { |_, binding| binding.key?("from") }

      def literal_inputs = @node.fetch("inputs", {}).reject { |_, binding| binding.key?("from") }.transform_values { |binding| binding["value"] }

      def registered = (@run.config["workflow_tools"] || {})[@node["tool"]]

      def remember(fields) = (@record = @record.merge(fields.compact))

      def block(message) = raise(ToolBlocked.new(message, @record))

      def note(result)
        @record = @record.merge("evidence_sha256" => Contract.digest(result), "warnings" => result["warnings"]).compact
        result
      end
    end
  end
end
