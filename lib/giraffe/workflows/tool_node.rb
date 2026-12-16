# frozen_string_literal: true

require "json"
require_relative "contract"
require_relative "tool_selection"
require_relative "tool_store"
require_relative "../checks/sandi_status"

module Giraffe
  module Workflows
    # A tool node stops with the attempt record as it stood, so the gate can keep the evidence.
    class ToolBlocked < Error
      attr_accessor :record
      attr_writer :repairable

      def self.build(message, record:, repairable: false)
        error = new(message)
        error.record = record
        error.repairable = repairable
        error
      end

      def repairable? = !repairable.nil? && repairable

      private

      attr_reader :repairable
    end

    # Runs a registered tool on the clean candidate. Its argv is repository configuration; a panel or model only
    # chose the label and declared inputs. Selector links narrow a test node without skipping required checks;
    # general links pass structured JSON values directly and fail closed when missing or stale.
    class ToolNode
      def initialize(run:, node:, progress:, context:)
        @run, @node, @progress, @context = run, node, progress, context
      end

      # Returns the summary and the attempt record to save.
      def call(entry)
        @record = entry
        [perform, record]
      end

      private

      attr_reader :run, :node, :progress, :context, :record

      def perform
        verify_pin!
        required_checks if selector.selection_links?(links)
        return unusable("tool_unavailable", message: "The registered tool is missing.") unless registered
        execute
      end

      def execute
        inputs, selection = plan_inputs
        remember("tool_version" => registered["version"], "resolved_inputs" => summary_inputs(inputs), "selection" => selection)
        result = run_tool(inputs)
        result["status"] == "ok" ? conclude(result["outputs"], selection: selection) : failed_run(result, selection: selection)
      end

      def plan_inputs
        chosen, selection = links.empty? ? [{}, nil] : selector.resolve(links)
        [literal_inputs.merge(chosen), selection]
      rescue ToolSelection::InputUnavailable => error
        block(error.message)
      end

      def conclude(outputs, selection:)
        remember(store_outputs(outputs))
        record_sandi(outputs) if node["tool"].casecmp?("sandi")
        selection = finish_selection(selection, outputs: outputs) if selection
        block_on_report(outputs)
        ToolSelection.summary(selection)
      end

      def record_sandi(outputs)
        report = SandiStatus.tool_report(outputs)
        SandiStatus.record(run, attempt: record["attempt_id"], reports: [report]) if report
      end

      def store_outputs(outputs)
        ToolStore.store(run.directory, attempt_id: record["attempt_id"], outputs: outputs)
      rescue ToolStore::StorageError => error
        block("output_unretainable: #{error.message}")
      end

      def finish_selection(selection, outputs:)
        done = selector.finish(selection, outputs: outputs)
        remember("selection" => done)
        return done unless done["ran"].empty?
        why = done["reason_code"] ? " after #{done['reason_code']}" : ""
        block("zero_tests_run: #{node['tool']} ran 0 tests#{why}", repairable: true)
      end

      # A tool declaring `pass` fails closed unless `pass == true` and keeps bounded evidence for repair.
      def block_on_report(outputs)
        return unless Array(registered["outputs"]).include?("pass")
        return if outputs["pass"] == true
        remember("evidence" => ToolStore.compact_evidence(outputs))
        block(ToolReport.blocked(node["tool"], outputs: outputs), repairable: true)
      end

      def failed_run(result, selection:)
        context_note = selection && selection["reason_code"] ? " after #{selection['reason_code']}, the full test set could not run" : ""
        code = result["status"] == "invalid" ? "output_invalid" : "tool_unavailable"
        unusable(code, message: "The tool did not complete (#{result['status']})#{context_note}.")
      end

      # Launch pins every key of the registered tool; any drift or removal is refused, not substituted.
      def verify_pin!
        pinned = run.state.dig("config", "workflow_tools", node["tool"])
        return if registered && pinned && registered == pinned
        block("tool_changed: the registered tool differs from the version and inputs pinned at launch")
      end

      def run_tool(inputs)
        ToolStore.with_input_args(inputs) do |args|
          definition = registered.merge("argv" => registered["argv"] + args)
          note(context.git.read_only(context.worktree) { context.checks.run_tool(context.worktree, tool: definition) })
        end
      end

      # The required checks run whatever a selector chose, and a red one stops the gate for repair.
      def required_checks
        commands = Array(run.config["checks"]) + Array(run.config["lint"])
        results = ToolReport.required_checks(run.config, results: context.read_only_checks(commands))
        remember("required_checks" => results)
        block("required_checks_failed: a required check exited nonzero", repairable: true) unless results.all? { |row| row["exit_code"].zero? }
      end

      # Only an explicitly declared selector that feeds another node completes degraded so dependants run full.
      def unusable(code, message:)
        block("#{code}: #{message}") unless registered&.dig("role") == "selector" && feeds_others?
        remember("outputs" => {}, "reason_code" => code == "output_invalid" ? "selection_invalid" : "selection_unavailable")
        "Unavailable (#{record['reason_code']}); dependants run the full test set"
      end

      def feeds_others?
        run.state.dig("config", "workflow_snapshot", "nodes").to_a.any? do |row|
          row.fetch("inputs", {}).values.any? { |binding| binding.dig("from", "node") == node["id"] }
        end
      end

      def summary_inputs(inputs)
        JSON.generate(inputs).bytesize <= ToolStore::MAX_INLINE_BYTES ? inputs : inputs.transform_values { "<offloaded>" }
      end

      def selector = ToolSelection.new(run: run, progress: progress, candidate_sha: record["candidate_sha"], worktree: context.worktree)
      def links = node.fetch("inputs", {}).select { |_, binding| binding.key?("from") }
      def literal_inputs = node.fetch("inputs", {}).reject { |_, binding| binding.key?("from") }.transform_values { |binding| binding["value"] }
      def registered = run.config["workflow_tools"].then { |tools| tools.is_a?(Hash) ? tools[node["tool"]] : nil }
      def remember(fields) = (@record = record.merge(fields.compact))
      def block(message, repairable: false) = raise(ToolBlocked.build(message, record: record, repairable: repairable))
      def note(result) = result.tap { @record = record.merge("evidence_sha256" => Contract.digest(result), "warnings" => result["warnings"]).compact }
    end
  end
end
