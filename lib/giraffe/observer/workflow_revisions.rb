# frozen_string_literal: true

require_relative "../local_store"
require_relative "../run_state"

module Giraffe
  class Observer
    # Projects a run's linked workflow_revision chain and safe per-revision diffs for the Activity drawer.
    class WorkflowRevisions
      def self.of(run)
        run.workflow ? new(run).call : []
      end

      def initialize(run) = @run = run

      def call
        rows = LocalStore.read_states(@run.path)
        chain, times = RunState.workflow_chain(rows), timestamps_by_revision(rows)
        chain.each_with_index.map { |entry, index| project(entry, index.positive? ? chain[index - 1] : nil, times[entry["id"]]) }
      rescue Error, SystemCallError, JSON::ParserError
        []
      end

      private

      def timestamps_by_revision(rows)
        rows.each_with_object({}) do |row, map|
          id = row.dig("workflow_revision", "id") || 1
          map[id] ||= row["updated_at"] || row["created_at"]
        end
      end

      def project(entry, previous, recorded_at)
        marker, snap = entry["revision"], entry["snapshot"] || {}
        prev_snap = previous&.fetch("snapshot", nil) || {}
        base_fields(entry["id"], marker, snap, recorded_at).merge(diff_fields(snap, prev_snap)).compact
      end

      def base_fields(id, marker, snap, recorded_at)
        {"id" => id, "parent_revision_id" => marker&.dig("parent_revision_id"), "actor" => marker&.dig("actor"),
         "recorded_at" => recorded_at, "kind" => revision_kind(marker), "finish" => snap["finish"],
         "digest" => snap["digest"], "insertion_point" => marker&.dig("insertion_point"), "promotion" => marker&.dig("promotion")}
      end

      def revision_kind(marker)
        return "initial" unless marker
        marker.key?("promotion") ? "promotion" : "insertion"
      end

      def diff_fields(snap, prev_snap)
        prev_ids = Array(prev_snap["nodes"]).map { |node| node["id"] }
        added_nodes = Array(snap["nodes"]).reject { |node| prev_ids.include?(node["id"]) }
                                          .map { |node| node.slice("id", "name", "kind", "before").compact }
        added_steps = Array(snap["steps"]) - Array(prev_snap["steps"])
        {"added_nodes" => (added_nodes unless added_nodes.empty?), "added_steps" => (added_steps unless added_steps.empty?)}
      end
    end
    private_constant :WorkflowRevisions
  end
end
