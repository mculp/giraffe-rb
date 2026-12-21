# frozen_string_literal: true

require "time"
require_relative "call_ledger"

module Giraffe
  # A compact end-of-run report for CLI and local callers: completion message, PR URL(s),
  # a few run statistics and the journal path. It reads recorded state only.
  class RunSummary
    COMPLETE = %w[planned verified draft_pr delivered].freeze

    def self.for(run) = new(run).to_h

    def initialize(run)
      @run = run
      @state = run.state
    end

    def to_h
      summary = {"complete" => complete?, "status" => state["status"], "run_jsonl" => run.path, "stats" => stats}
      return summary unless complete?
      summary.merge("message" => message, "pr_url" => pr_url, "pr_urls" => pr_urls).compact
    end

    def pr_urls
      @pr_urls ||= parent? ? descendant_urls : [own_url].compact
    end

    private

    attr_reader :run, :state

    def complete? = COMPLETE.include?(state["status"])
    def parent? = %w[project milestone].include?(state["kind"])

    def message
      return "Run complete. PR: #{pr_url}" if pr_url
      return "Run complete. PRs: #{pr_urls.join(', ')}" if pr_urls.any?
      state["status"] == "delivered" ? "Run complete. No pull request URL was recorded." : "Run complete. Status: #{state['status']}."
    end

    def pr_url = pr_urls.one? ? pr_urls.first : nil

    def own_url
      pub = run.coordinator.recorded_view(verify_blobs: false)["publication"]
      return unless pub.is_a?(Hash) && pub["repository"] && pub["number"] && pub["github_com"]
      "https://github.com/#{pub['repository']}/pull/#{pub['number']}"
    rescue StandardError
      nil
    end

    def descendant_urls
      state.fetch("children", {}).values.flat_map { |record| child_urls(record) }.uniq
    end

    def child_urls(record)
      path = File.join(run.config["runs_dir"], record["child_run_id"].to_s, "run.jsonl")
      return [] unless File.file?(path)
      RunSummary.new(Run.load(path)).pr_urls
    rescue Error, SystemCallError
      []
    end

    def stats
      ledger = CallLedger.new(run)
      entries = ledger.entries.values
      basic_stats.merge(cost_stats(ledger, entries: entries)).merge(progress_stats)
    rescue StandardError
      basic_stats
    end

    def basic_stats = {"ticket" => state.dig("ticket", "id"), "workflow" => state.dig("config", "workflow_snapshot", "name")}

    def cost_stats(ledger, entries:)
      {"calls" => entries.count { |entry| entry["role"] }, "charged_usd" => settled(entries),
       "reserved_usd" => reserved(entries), "budget_usd" => state.dig("config", "run_budget_usd")}
    end

    def settled(entries)
      (entries.reject { |entry| entry["state"] == "started" }.sum { |entry| entry.fetch("charge", 0.0) } + 0.0).round(4)
    end

    def progress_stats = {"events" => run.events.length, "created_at" => state["created_at"], "candidate_sha" => candidate}

    def reserved(entries)
      entries.select { |entry| entry["state"] == "started" }.sum { |entry| entry.fetch("charge", 0.0) }.round(4)
    end

    def candidate
      return nil if parent?
      run.coordinator.recorded_view(verify_blobs: false).dig("projection", "current_candidate")
    end
  end
end
