# frozen_string_literal: true

require_relative "retry_history"
require_relative "workflows/contract"

module Giraffe
  # What a run's history shows beyond its nodes: every retry and every skip, each with the reason it carries.
  # An entry with no reason is never listed.
  module RunHistory
    module_function

    def of(run, candidate: nil)
      {"retries" => RetryHistory.call(run.events, plan: run.state.dig("config", "workflow_snapshot")), "skips" => skips(run.state, candidate: candidate)}
    end

    def skips(state, candidate: nil)
      recorded = recorded_skips(state, candidate: candidate)
      seen = recorded.map { |row| row["node"] }
      recorded + declared_skips(state, seen: seen)
    end

    def recorded_skips(state, candidate:)
      state.fetch("runtime", {}).fetch("skipped_steps", {}).filter_map do |node, row|
        next if row["reason"].to_s.strip.empty?
        {"node" => node, "rule" => row["rule"], "reason" => row["reason"],
         "candidate_sha" => row["candidate_sha"], "current" => row["candidate_sha"].nil? || row["candidate_sha"] == candidate}
      end
    end

    def declared_skips(state, seen:)
      plan = state.dig("config", "workflow_snapshot")
      return [] unless plan.is_a?(Hash)
      Array(plan["skips"]).filter_map { |entry| declared_row(entry, plan: plan, seen: seen) }
    end

    def declared_row(entry, plan:, seen:)
      return unless entry.is_a?(Hash) && !seen.include?(entry["node"]) && !entry["reason"].to_s.strip.empty?
      return unless Workflows::Contract::OPTIONAL_STAGES.include?(entry["node"]) && Array(plan["steps"]).include?(entry["node"])
      {"node" => entry["node"], "rule" => "template_skip", "reason" => entry["reason"], "candidate_sha" => nil, "current" => true}
    end
  end
end
