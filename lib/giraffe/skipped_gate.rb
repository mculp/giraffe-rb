# frozen_string_literal: true

require_relative "workflows/contract"

module Giraffe
  # A conditional gate or declared workflow skip the run does not start is shown as skipped, with the rule and the
  # reason, so that it reads differently from a node that completed and from one outside the run's scope.
  module SkippedGate
    module_function

    def mark(run, row:, candidate:)
      skip = recorded_skip(run, node: row["id"], candidate: candidate) || declared_skip(run, node: row["id"])
      return row unless skip
      row.merge("status" => "skipped", "skip" => skip)
    end

    def recorded_skip(run, node:, candidate:)
      record = run.state.fetch("runtime", {}).fetch("skipped_steps", {})[node]
      return unless record && (record["candidate_sha"].nil? || record["candidate_sha"] == candidate)
      record.slice("rule", "reason")
    end

    def declared_skip(run, node:)
      plan = run.workflow
      return unless plan.is_a?(Hash) && Workflows::Contract::OPTIONAL_STAGES.include?(node) && Array(plan["steps"]).include?(node)
      entry = Array(plan["skips"]).find { |item| item.is_a?(Hash) && item["node"] == node && !item["reason"].to_s.strip.empty? }
      {"rule" => "template_skip", "reason" => entry["reason"]} if entry
    end
  end
end
