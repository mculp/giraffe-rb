# frozen_string_literal: true

module Giraffe
  class Observer
    # Projects per-role and per-node spend and turn counts from recorded runtime.calls.
    class UsageSummary
      ROLE_NODE = {
        "triage" => "TRIAGE", "investigate" => "INVESTIGATE", "plan" => "PLAN",
        "reproduce" => "REPRODUCE", "build" => "BUILD", "review" => "BUILD",
        "audit" => "VERIFY", "spec_audit" => "VERIFY", "pr_body" => "PUBLISH",
        "bot_feedback" => "BOT-FEEDBACK"
      }.freeze

      def initialize(run)
        @calls = run.state.dig("runtime", "calls").to_h.values.select { |entry| billed?(entry) }
      end

      def by_role
        aggregate(calls)
      end

      def for_node(node_id, attempts:)
        matched = matching_calls(node_id, attempt_ids: attempts.map { |row| row["attempt_id"] }.compact)
        return if matched.empty?
        summary(matched).merge("roles" => aggregate(matched))
      end

      private

      attr_reader :calls

      def billed?(entry)
        entry.is_a?(Hash) && entry["role"].is_a?(String) && !entry["role"].empty? && entry["charge"].is_a?(Numeric)
      end

      def matching_calls(node_id, attempt_ids:)
        calls.select do |entry|
          entry["attempt"] ? attempt_ids.include?(entry["attempt"]) : ROLE_NODE[entry["role"]] == node_id
        end
      end

      def aggregate(rows)
        rows.group_by { |entry| entry["role"] }
            .map { |role, entries| summary(entries).merge("role" => role) }
            .sort_by { |row| [-row["cost_usd"], row["role"]] }
      end

      def summary(rows)
        cost = rows.sum { |entry| entry["charge"].to_f }.round(4)
        turns = rows.sum { |entry| entry.dig("usage", "turns").to_i }
        {"cost_usd" => cost, "turns" => turns, "calls" => rows.size}
      end
    end
    private_constant :UsageSummary
  end
end
