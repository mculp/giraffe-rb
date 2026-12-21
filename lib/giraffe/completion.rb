# frozen_string_literal: true

require "json"
require "time"
require_relative "call_ledger"
require_relative "cost_split"
require_relative "observer/bot_feedback_warnings"
require_relative "../../scripts/outcome_contract"

module Giraffe
  # What a delivered run reports at the CLI or observer: its pull request, headline stats and run journal.
  class Completion
    COMMANDS = %w[start resume harness].freeze
    FILE = "completion.json"

    def self.finish(command, run:, result:)
      return result unless run && result.is_a?(Hash) && run.state["status"] == "delivered" && COMMANDS.include?(command)
      completion = new(run)
      completion.record
      completion.lines.each { |line| warn line }
      result.merge("pr_url" => completion.summary["pr_url"], "stats" => completion.summary.except("journal")).compact
    end

    def initialize(run) = @run = run

    def summary
      @summary ||= build_summary
    end

    def lines
      stats = summary
      [complete_line(stats), stats_line(stats), "Journal: #{stats['journal']}"]
    end

    def record
      File.write(File.join(run.directory, FILE), JSON.generate(payload), mode: "w", perm: 0o600)
      payload
    rescue SystemCallError
      nil
    end

    private

    attr_reader :run

    def build_summary
      snapshot = run.coordinator.snapshot
      pr = publish_manifest(snapshot)&.fetch("pull_request", {}) || {}
      details(snapshot).merge("pr_url" => pr["url"], "pr_number" => pr["number"])
    end

    def payload
      stats = summary
      stats.merge("status" => run.state["status"], "message" => complete_line(stats), "lines" => lines)
           .merge(Observer::BotFeedbackWarnings.project(run))
    end

    def details(snapshot)
      cost = CostSplit.of(run)
      {"ticket" => run.state.dig("ticket", "id"), "candidate_sha" => snapshot.dig("published", "candidate_sha"),
       "model_calls" => charges, "cost_usd" => cost["total_usd"].round(4), "settled_usd" => cost["settled_usd"],
       "reserved_usd" => cost["reserved_usd"], "duration_seconds" => duration_seconds(snapshot.fetch("events")),
       "red_edges" => snapshot.fetch("events").count { |event| event["e"] == "edge" }, "journal" => run.path}
    end

    def complete_line(stats)
      "Run complete: #{stats.fetch('pr_url', nil) || '(no pull request URL recorded)'}"
    end

    def stats_line(stats)
      "Stats: ticket=#{stats['ticket']} model_calls=#{stats['model_calls']} cost_usd=#{format('%.4f', stats['cost_usd'])} " \
        "duration=#{stats['duration_seconds']}s red_edges=#{stats['red_edges']} candidate=#{stats['candidate_sha'].to_s[0, 7]}"
    end

    def publish_manifest(snapshot)
      candidate = snapshot.dig("published", "candidate_sha")
      artifact = current_publish(snapshot, candidate: candidate)
      artifact && PrGraph::OutcomeContract.new.read_artifact!(artifact, artifact_path: run.path)
    rescue StandardError
      nil
    end

    def current_publish(snapshot, candidate:)
      snapshot.fetch("artifacts").reverse.find do |row|
        row["family"] == "publish_manifest" && row["status"] == "current" && row["candidate_sha"] == candidate
      end
    end

    def charges = run.state.fetch("runtime", {}).fetch("calls", {}).values.count { |entry| entry.key?("charge") }

    def duration_seconds(events)
      stamps = events.filter_map { |event| timestamp(event["ts"]) }
      stamps.size >= 2 ? (stamps.last - stamps.first).round : 0
    end

    def timestamp(value)
      Time.iso8601(value) if value
    rescue ArgumentError
      nil
    end
  end
end
