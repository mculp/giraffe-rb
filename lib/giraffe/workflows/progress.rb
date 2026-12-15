# frozen_string_literal: true

require_relative "contract"

module Giraffe
  module Workflows
    # Use the candidate and the actual prerequisite attempts, not a display
    # label or the journal cursor. Repairing a build invalidates its old gates.
    class Progress
      ATTEMPT_KEYS = %w[attempt_id iteration result candidate_sha approved_at actor request_id note started_at finished_at evidence_sha256].freeze
      def initialize(state, graph)
        @plan = state.dig("config", "workflow_snapshot")
        @records = state.dig("runtime", "workflow_progress") || {}
        @graph = graph
      end

      def candidate
        builds = @graph["artifacts"].select { |a| a["family"] == "build_manifest" && a["status"] == "current" }
        builds.first["candidate_sha"] if builds.one?
      end

      def subject(node)
        stage = node.fetch("before")
        attempts = Contract::DEPENDENCIES.fetch(stage).map { |name| last_completed(name) }
        repair = last_repair if stage == "BUILD"
        attempts << repair if repair
        Contract.digest([base_digest, node.fetch("id"), attempts, commit(node)])
      end

      # An inserted gate changes the plan's own digest. Existing nodes stay
      # bound to the pinned base, so earlier attempts and evidence remain valid.
      def base_digest = @plan["base_digest"] || @plan["digest"]

      def commit(node) = %w[VERIFY PUBLISH].include?(node["before"]) ? candidate : nil

      def current(node)
        record = @records[node["id"]]
        record if record && record["subject"] == subject(node)
      end

      def attempts(node, status)
        record = @records[node["id"]]
        return [] unless record
        previous = record.fetch("history", []).map { |row| public_attempt(row, node, row["status"]) }
        previous + [public_attempt(record, node, status)]
      end

      def pending(stage)
        group = @plan["nodes"].select { |node| node["before"] == stage }
        ordered = @plan["steps"].filter_map { |id| group.find { |n| n["id"] == id } }
        ordered.find { |node| current(node)&.fetch("status") != "completed" }
      end

      def assert_ready!(stage)
        raise Invalid, "This engine cannot execute the pinned workflow." unless Contract.compatible?(@plan)
        raise Invalid, "The workflow ends before #{stage}." unless @plan["steps"].include?(stage)
        gate = pending(stage)
        raise Invalid, "#{stage} requires #{gate['name']}." if gate
      end

      private

      # Each repair needs fresh gates before Build, even with the same Plan and Worktree.
      def last_repair
        edge = @graph.fetch("edges", []).reverse_each.find { |row| row["to"] == "BUILD" && (row["from"] == "VERIFY" || row["finding_id"]) }
        edge&.fetch("from_attempt_id")
      end

      def public_attempt(row, node, status)
        status = "superseded" if row["subject"] != subject(node)
        row.slice(*ATTEMPT_KEYS).merge("state" => status)
      end

      def last_completed(name)
        rows = @graph["attempts"].values.select { |a| a["node"] == name && a["state"] == "closed" }
        rows.max_by { |row| row["done_seq"] }&.fetch("attempt_id")
      end
    end
  end
end
