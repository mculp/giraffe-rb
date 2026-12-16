# frozen_string_literal: true

module Giraffe
  module Items
    StatusResult = Data.define(:status, :status_note, :cancel_reason)

    # Maps one Giraffe node's authoritative state into Orca's six native Item statuses.
    class StatusMap
      NOTE_LIMIT = 200
      TERMINAL_RUN = %w[planned verified draft_pr delivered cancelled].freeze
      STARTED_NODE = %w[active waiting_for_answers completed failed unconfirmed changes_requested paused].freeze

      def initialize(run:, nodes_by_id:)
        @run, @nodes_by_id = run, nodes_by_id
      end

      def resolve(node, question: nil)
        return needs_you if needs_you?(node, question: question)
        return StatusResult.new(status: "in-progress", status_note: nil, cancel_reason: nil) if node["status"] == "active"
        return StatusResult.new(status: "done", status_note: nil, cancel_reason: nil) if node["status"] == "completed"
        canceled_status(node) || failed_or_paused(node) || pending_status(node)
      end

      private

      attr_reader :run, :nodes_by_id

      def needs_you = StatusResult.new(status: "needs-you", status_note: nil, cancel_reason: nil)
      def waiting(note) = StatusResult.new(status: "waiting", status_note: clip_note(note), cancel_reason: nil)
      def planned = StatusResult.new(status: "planned", status_note: nil, cancel_reason: nil)
      def canceled(reason) = StatusResult.new(status: "canceled", status_note: nil, cancel_reason: clip_note(reason))

      def needs_you?(node, question:)
        return true if question || %w[waiting_for_answers changes_requested].include?(node["status"])
        return true if node["id"] == "BUILD" && node["status"] == "paused" && run["build_interruption"]
        failed_stop?(node) || (node["status"] == "paused" && !run["error"].to_s.empty?)
      end

      def failed_stop?(node)
        %w[failed unconfirmed].include?(node["status"]) && !repair_in_flight?(node)
      end

      def repair_in_flight?(node)
        return false if run["status"] == "paused" && !run["error"].to_s.empty?
        build = nodes_by_id["BUILD"]
        return false unless build && %w[runnable active].include?(build["status"])
        Array(run["retries"]).any? { |row| row["trigger"] == node["id"] } || node["id"] == "VERIFY"
      end

      def canceled_status(node)
        return canceled("Run cancelled") if node["status"] == "cancelled"
        return nil unless node["status"] == "skipped"
        canceled(node.dig("skip", "reason") || "Skipped by workflow")
      end

      def failed_or_paused(node)
        return waiting(repair_note(node)) if %w[failed unconfirmed].include?(node["status"])
        return waiting("Run paused; ready to resume") if node["status"] == "paused"
        nil
      end

      def repair_note(node)
        sha = [node["artifacts"].last&.dig("candidate_sha"), run["candidate_sha"]].compact.first
        detail = [node["reason"], node.dig("attempts", -1, "reason")].compact.first
        detail = detail.nil? ? "check failed" : detail
        sha ? "Failed on #{sha[0, 7]}; waiting for BUILD repair (#{detail})" : "Failed; waiting for BUILD repair (#{detail})"
      end

      def pending_status(node)
        return waiting(requeue_note(node)) if node["status"] == "runnable" && node["attempts"].any?
        return waiting(blocked_note(node)) if upstream_active?(node) || (node["status"] == "runnable" && active_run?)
        planned
      end

      def requeue_note(node)
        "Queued for repair attempt ##{node['attempts'].size + 1}"
      end

      def active_run? = !TERMINAL_RUN.include?(run["status"]) && run["status"] != "queued"

      def upstream_active?(node)
        Array(node["dependencies"]).any? { |dep| STARTED_NODE.include?(nodes_by_id.dig(dep, "status")) }
      end

      def blocked_note(node)
        [Array(node["blocked_reasons"]).first, node["reason"], default_waiting_note(node)].compact.first
      end

      def default_waiting_note(node)
        deps = Array(node["dependencies"])
        deps.empty? ? "Ready for runner" : "Waiting for #{deps.join(' + ')}"
      end

      def clip_note(text)
        clean = text.to_s.gsub(/\s+/, " ").strip
        clean = "Waiting on upstream work" if clean.empty?
        clean.length <= NOTE_LIMIT ? clean : "#{clean[0, NOTE_LIMIT - 1]}…"
      end
    end
  end
end
