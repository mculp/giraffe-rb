# frozen_string_literal: true

require_relative "../build_interruptions"
require_relative "../resume_recovery"
require_relative "../config"

module Giraffe
  class Observer
    # Read-only summary of open BUILD dirty-worktree / max-turns interruptions for the Orca panel.
    module InterruptionSummary
      module_function

      def of(run)
        log = BuildInterruptions.new(run)
        entries = log.open_entries
        return nil if entries.empty?
        pinned = Integer(run.state.dig("config", "max_turns") || Config::DEFAULTS.fetch("max_turns"))
        build(entries.map { |entry| unit_summary(entry, log: log, pinned: pinned) })
      end

      def unit_summary(entry, log:, pinned:)
        granted = log.turn_grant(entry["unit_key"])&.fetch("amount", 0) || 0
        current = pinned + granted
        {"unit_key" => entry["unit_key"], "reason" => entry["reason"], "modified" => Array(entry["modified"]),
         "untracked" => Array(entry["untracked"]), "current_turns" => current,
         "max_turns" => ResumeRecovery::MAX_TURNS, "remaining_turns" => [ResumeRecovery::MAX_TURNS - current, 0].max}
      end

      def build(units)
        exhausted = units.select { |u| u["reason"] == "max_turns" }
        {"units" => units, "has_max_turns" => exhausted.any?,
         "modified" => units.flat_map { |u| u["modified"] }.uniq.sort,
         "untracked" => units.flat_map { |u| u["untracked"] }.uniq.sort,
         "max_turns" => ResumeRecovery::MAX_TURNS}.merge(turn_limits(exhausted))
      end

      def turn_limits(exhausted)
        return {} if exhausted.empty?
        {"current_turns" => exhausted.map { |u| u["current_turns"] }.max,
         "remaining_turns" => exhausted.map { |u| u["remaining_turns"] }.min}
      end

      private_class_method :unit_summary, :build, :turn_limits
    end
  end
end
