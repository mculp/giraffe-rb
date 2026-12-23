# frozen_string_literal: true

require_relative "contract"
require_relative "selection"
require_relative "tool_store"

module Giraffe
  module Workflows
    # Resolves linked tool inputs for one candidate. Selector outputs go through path and freshness
    # validation and fall back to the full test set on any problem. General outputs pass through as
    # JSON values and fail closed if the upstream output is missing or stale.
    class ToolSelection
      class InputUnavailable < Error; end

      # Stands in for the names of the tests when a tool ran everything and did not list them.
      FULL_SET = ["full configured test set"].freeze

      def initialize(run:, progress:, candidate_sha:, worktree:)
        @run, @progress, @candidate_sha, @worktree = run, progress, candidate_sha, worktree
      end

      def selection_links?(links)
        links.values.any? { |binding| selector_source?(binding.dig("from", "node")) }
      end

      # Returns [resolved_inputs, selection_summary_or_nil].
      def resolve(links)
        sel, general = links.partition { |_, binding| selector_source?(binding.dig("from", "node")) }.map(&:to_h)
        passed = general.transform_values { |binding| resolve_general(binding.fetch("from")) }
        return [passed, nil] if sel.empty?
        chosen, summary = resolve_selection(sel)
        [passed.merge(chosen), summary]
      end

      # Adds what actually ran: the tool's own report, else what was selected, else the full set.
      def finish(selection, outputs:)
        ran = outputs["ran"] if outputs["ran"].is_a?(Array) && outputs["ran"].all?(String)
        ran ||= selection["status"] == "applied" ? selection["selected"].map { |row| row["path"] } : FULL_SET
        selection.merge("ran" => ran)
      end

      def self.summary(selection)
        return "Tool completed" unless selection
        return "Ran #{selection['ran'].size} selected test(s)" if selection["status"] == "applied"
        "Ran the full test set (#{selection['reason_code']})"
      end

      private

      attr_reader :run, :progress, :candidate_sha, :worktree

      def resolve_selection(links)
        judged = links.map { |name, binding| [name, *judge(binding["from"])] }
        failure = judged.find { |_, _, code| code }
        return [{}, fallback(failure.last)] if failure
        [judged.to_h { |name, rows, _| [name, rows.map { |row| row["path"] }] }, applied(judged.flat_map { |_, rows, _| rows })]
      end

      def resolve_general(from)
        source = node_for(from["node"])
        upstream = source && run.state.dig("runtime", "workflow_progress", from["node"])
        outputs = current_outputs(source, upstream: upstream)
        raise InputUnavailable, "input_unavailable: #{from['node']}.#{from['output']} is unavailable or stale" unless outputs&.key?(from["output"])
        outputs.fetch(from["output"])
      end

      def current_outputs(source, upstream:)
        return nil unless source && upstream.is_a?(Hash) && upstream["status"] == "completed"
        return nil if upstream["candidate_sha"] != candidate_sha || upstream["subject"] != progress.subject(source)
        ToolStore.read(run.directory, record: upstream)
      end

      def judge(from)
        source = node_for(from["node"])
        return [nil, "selection_unavailable"] unless source
        upstream = hydrated(run.state.dig("runtime", "workflow_progress", from["node"]))
        current = {"candidate_sha" => candidate_sha, "subject" => progress.subject(source)}
        Selection.judge(upstream, name: from["output"], current: current, worktree: worktree)
      end

      def hydrated(record)
        return record unless record.is_a?(Hash) && !record.key?("outputs")
        outputs = ToolStore.read(run.directory, record: record)
        outputs ? record.merge("outputs" => outputs) : record
      end

      def selector_source?(node_id)
        source = node_for(node_id)
        tools = run.config["workflow_tools"]
        source && tools.is_a?(Hash) && tools.dig(source["tool"], "role") == "selector"
      end

      def node_for(node_id)
        run.state.dig("config", "workflow_snapshot", "nodes").to_a.find { |row| row["id"] == node_id }
      end

      def fallback(code)
        {"status" => "fallback", "reason_code" => code, "action" => "ran the full configured test set", "selected" => []}
      end

      def applied(selected)
        {"status" => "applied", "action" => "ran only the selected tests", "selected" => selected}
      end
    end

    # What a blocking report says: the files that regressed, only names that are safe to show.
    module ToolReport
      SAFE_NAME = /\A[\p{L}\p{N}._\/ -]{1,100}\z/

      def self.blocked(tool, outputs:)
        files = Array(outputs["regressed"]).grep(String).select { |name| name.match?(SAFE_NAME) }.first(5)
        where = files.empty? ? "" : " in #{files.join(', ')}"
        "tool_blocked: #{tool} failed#{where}; fix them, then recheck on the changed candidate"
      end

      # Labels required checks without exposing command argv in run state or UI snapshots.
      def self.required_checks(config, results:)
        named = config["workflow_checks"].then { |checks| checks.is_a?(Hash) ? checks.invert : {} }
        checks = Array(config["checks"]).size
        results.each_with_index.map do |row, index|
          {"label" => check_label(named, command: row["command"], index: index, checks: checks), "exit_code" => row["exit_code"]}
        end
      end

      def self.check_label(named, command:, index:, checks:)
        named.fetch(command) { index < checks ? "Required check #{index + 1}" : "Lint check #{index - checks + 1}" }
      end
    end
  end
end
