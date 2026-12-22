# frozen_string_literal: true

require_relative "../model_usage"
require_relative "hierarchy"

module Giraffe
  class Runs
    # One listed run: catalog row enriched with the run snapshot when it can be read.
    class Row
      ACTIVE = %w[active running waiting_for_answers paused failed].freeze
      attr_reader :pr, :updated_at, :charged_usd, :settled_usd, :reserved_usd, :hierarchy, :selector

      def self.build(row, observer:)
        result = detail(row, observer: observer)
        new(row, snapshot: result.fetch("run", {}), catalog: result.fetch("runs", []))
      end

      def self.detail(row, observer:)
        observer.read(row["run_id"])
      rescue StandardError
        {}
      end

      def initialize(row, snapshot:, catalog:)
        @row = row
        @hierarchy = Hierarchy.of(row, snapshot: snapshot, catalog: catalog)
        @pr, @updated_at = publication(snapshot), updated(snapshot)
        @charged_usd, @settled_usd, @reserved_usd = costs(snapshot)
        Array(snapshot["nodes"]).each { |node| visit(node) }
      end

      def run_id = row["run_id"]
      def ticket = row["ticket"]
      def status = row["status"]
      def restored = row["restored"] == true
      def created_at = row["created_at"]
      def step = active || completed || "-"

      def to_h
        {run_id:, ticket:, status:, step:, pr:, created_at:, updated_at:, restored:,
         charged_usd:, settled_usd:, reserved_usd:}.merge(hierarchy, {selector:}.compact)
      end

      private

      attr_reader :row, :active, :completed

      def costs(snapshot)
        snapshot.values_at("charged_usd", "settled_usd", "reserved_usd").map { |value| value if ModelUsage.valid_cost?(value) }
      end

      # Use the last current selector in workflow order during the same pass that chooses the step.
      def visit(node)
        @active = node["id"] if !active && ACTIVE.include?(node["status"])
        @completed = node["id"] if node["status"] == "completed"
        @selector = selection(node["selector"]) if node["selector"]
      end

      def selection(result)
        count = result.dig("truncated", "outputs.tests") || result.fetch("tests").size
        code = result["reason"].to_s[/\A[a-z][a-z0-9_]{0,47}(?=:|\z)/] if result["fallback"]
        {test_count: count, fallback: result["fallback"], reason_code: code}.compact
      end

      def updated(snapshot) = Array(snapshot["events"]).last&.fetch("ts", nil) || created_at

      def publication(snapshot)
        pub = snapshot["publication"]
        return unless pub.is_a?(Hash)
        return "https://github.com/#{pub['repository']}/pull/#{pub['number']}" if pub["github_com"] == true
        "#{pub['repository']}##{pub['number']}"
      end
    end
  end
end
