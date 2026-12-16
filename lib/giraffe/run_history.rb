# frozen_string_literal: true

require_relative "retry_history"

module Giraffe
  # What a run's history shows beyond its nodes: every retry and every skip, each with the reason it carries.
  # An entry with no reason is never listed.
  module RunHistory
    module_function

    def of(run, candidate: nil)
      {"retries" => RetryHistory.call(run.events, plan: run.state.dig("config", "workflow_snapshot")), "skips" => skips(run.state, candidate: candidate)}
    end

    def skips(state, candidate: nil)
      state.fetch("runtime", {}).fetch("skipped_steps", {}).filter_map do |node, row|
        next if row["reason"].to_s.strip.empty?
        {"node" => node, "rule" => row["rule"], "reason" => row["reason"],
         "candidate_sha" => row["candidate_sha"], "current" => row["candidate_sha"].nil? || row["candidate_sha"] == candidate}
      end
    end
  end
end
