# frozen_string_literal: true

require_relative "selection"

module Giraffe
  module Workflows
    # Reads a linked selector's recorded result for one candidate. Any selection that cannot be trusted drops
    # every linked input, so the test tool runs its full configured set and says why.
    class ToolSelection
      def initialize(run, progress, candidate_sha, worktree)
        @run, @progress, @candidate_sha, @worktree = run, progress, candidate_sha, worktree
      end

      # Returns the inputs to pass and what happened.
      def resolve(links)
        judged = links.map { |name, binding| [name, *judge(binding["from"])] }
        failure = judged.find { |_, _, code| code }
        return [{}, fallback(failure.last)] if failure
        [judged.to_h { |name, rows, _| [name, rows.map { |row| row["path"] }] }, applied(judged.flat_map { |_, rows, _| rows })]
      end

      # Adds what actually ran: the tool's own report, else what was selected, else the full set.
      def finish(selection, outputs)
        ran = outputs["ran"] if outputs["ran"].is_a?(Array) && outputs["ran"].all?(String)
        ran ||= selection["status"] == "applied" ? selection["selected"].map { |row| row["path"] } : ["full configured test set"]
        selection.merge("ran" => ran)
      end

      def self.summary(selection)
        return "Tool completed" unless selection
        return "Ran #{selection['ran'].size} selected test(s)" if selection["status"] == "applied"
        "Ran the full test set (#{selection['reason_code']})"
      end

      private

      def judge(from)
        source = @run.state.dig("config", "workflow_snapshot", "nodes").to_a.find { |row| row["id"] == from["node"] }
        return [nil, "selection_unavailable"] unless source
        current = {"candidate_sha" => @candidate_sha, "subject" => @progress.subject(source)}
        Selection.judge(@run.state.dig("runtime", "workflow_progress", from["node"]), from["output"], current: current, worktree: @worktree)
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

      def self.blocked(tool, outputs)
        files = Array(outputs["regressed"]).grep(String).select { |name| name.match?(SAFE_NAME) }.first(5)
        where = files.empty? ? "" : " in #{files.join(', ')}"
        "tool_blocked: #{tool} failed#{where}; fix them, then recheck on the changed candidate"
      end

      # Labels required checks without exposing command argv in run state or UI snapshots.
      def self.required_checks(config, results)
        named = (config["workflow_checks"] || {}).invert
        checks = Array(config["checks"]).size
        results.each_with_index.map do |row, index|
          {"label" => check_label(named, row["command"], index, checks), "exit_code" => row["exit_code"]}
        end
      end

      def self.check_label(named, command, index, checks)
        named[command] || (index < checks ? "Required check #{index + 1}" : "Lint check #{index - checks + 1}")
      end
    end
  end
end
