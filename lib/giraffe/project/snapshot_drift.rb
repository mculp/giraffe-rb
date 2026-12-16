# frozen_string_literal: true

module Giraffe
  module Project
    # Informational diff between a pinned canonical project graph and a current canonical graph.
    class SnapshotDrift
      def initialize(pinned:, current:)
        @old, @now = pinned, current
      end

      def to_h
        result = diff_graphs
        result.merge("drifted" => result.values.any?(&:any?), "informational" => true, "summary" => summary(result))
      end

      private

      attr_reader :old, :now

      def diff_graphs
        old_ids, now_ids, old_edges, now_edges = issue_ids(old), issue_ids(now), edges(old), edges(now)
        {"new_blockers" => (now_edges - old_edges).map { |e| edge_row(e) }, "removed_blockers" => (old_edges - now_edges).map { |e| edge_row(e) },
         "added_issues" => now_ids - old_ids, "removed_issues" => old_ids - now_ids, "moved_milestones" => moved_milestones(old_ids & now_ids)}
      end

      def moved_milestones(shared)
        shared.filter_map do |id|
          from, to = milestone_of(old, issue: id), milestone_of(now, issue: id)
          {"issue" => id, "from" => from, "to" => to} unless from == to
        end
      end

      def issue_ids(canonical) = canonical["issues"].map { |i| i["id"] }
      def edges(canonical) = canonical["blockers"].map { |e| [e["blocker"], e["blocked"], e["required"]] }.uniq
      def edge_row(edge) = {"blocker" => edge[0], "blocked" => edge[1], "required" => edge[2]}.compact
      def milestone_of(canonical, issue:) = canonical["milestones"].find { |m| m["issue_ids"].include?(issue) }&.fetch("id", nil)
      def summary(result) = blocker_lines(result) + issue_lines(result) + moved_lines(result)

      def blocker_lines(result)
        result["new_blockers"].map { |e| "new blocker: #{e['blocker']} blocks #{e['blocked']}" } +
          result["removed_blockers"].map { |e| "blocker removed: #{e['blocker']} no longer blocks #{e['blocked']}" }
      end

      def issue_lines(result)
        result["added_issues"].map { |id| "issue added: #{id}" } + result["removed_issues"].map { |id| "issue removed: #{id}" }
      end

      def moved_lines(result)
        result["moved_milestones"].map { |m| "issue moved: #{m['issue']} from #{milestone_label(m['from'])} to #{milestone_label(m['to'])}" }
      end

      def milestone_label(name) = name.nil? ? "no milestone" : name
    end
  end
end
