# frozen_string_literal: true

require "digest"
require "json"
require_relative "preview"

module Giraffe
  module Project
    # The reviewed project graph, pinned on the project run at launch. Like Control::Review it is fingerprinted
    # (SHA-256 over the canonical graph) and, like Program.init in scripts/program.rb, written once: a second pin
    # is refused. Drift compares the pin with current Linear data and is purely informational.
    class PinnedSnapshot
      KEY = "project_snapshot"
      # Leaves >= 250 KiB headroom inside ContentScan::MAX_BYTES (1 MB) for config, children and runtime growth.
      MAX_GRAPH_BYTES = 750_000

      def self.fits?(graph) = JSON.generate(canonical(graph)).bytesize <= MAX_GRAPH_BYTES

      def self.canonical(graph)
        graph = graph.is_a?(Hash) ? graph : {}
        {"project" => graph["project"], "milestones" => sorted_milestones(graph),
         "issues" => rows(graph["issues"]).sort_by { |i| i["id"].to_s }, "blockers" => sorted_blockers(graph)}
      end

      def self.fingerprint(canonical) = Digest::SHA256.hexdigest(JSON.generate(canonical))

      def self.pin(run, graph:, expected_revision: nil)
        run.lock(expected_revision: expected_revision) { write_pin(run, graph: graph) }
      end

      def self.write_pin(run, graph:)
        raise Error, "only a project run pins a project snapshot" unless run.state["kind"] == "project"
        raise Error, "project snapshot is already pinned" if run.state[KEY]
        canonical = canonical(graph)
        raise Error, "project snapshot exceeds #{MAX_GRAPH_BYTES} bytes" if JSON.generate(canonical).bytesize > MAX_GRAPH_BYTES
        {"graph" => canonical, "fingerprint" => fingerprint(canonical)}.tap { |record| run.update(KEY => record) }
      end

      def self.read(run)
        record = run.state[KEY]
        return nil unless record.is_a?(Hash)
        record.slice("graph", "fingerprint").merge("intact" => fingerprint(canonical(record["graph"])) == record["fingerprint"])
      end

      def self.drift(pinned_graph, current:)
        old, now = canonical(pinned_graph), canonical(current)
        result = diff_graphs(old, now: now)
        result.merge("drifted" => result.values.any?(&:any?), "informational" => true, "summary" => summary(result))
      end

      def self.rows(list) = Array(list).select { |row| row.is_a?(Hash) }

      def self.sorted_milestones(graph)
        rows(graph["milestones"]).map { |m| m.merge("issue_ids" => Array(m["issue_ids"]).sort) }.sort_by { |m| m["id"].to_s }
      end

      def self.sorted_blockers(graph)
        rows(graph["blockers"]).sort_by { |e| [e["blocker"].to_s, e["blocked"].to_s, e["required"].to_s] }
      end

      def self.diff_graphs(old, now:)
        old_ids, now_ids = issue_ids(old), issue_ids(now)
        old_edges, now_edges = edges(old), edges(now)
        {"new_blockers" => (now_edges - old_edges).map { |e| edge_row(e) }, "removed_blockers" => (old_edges - now_edges).map { |e| edge_row(e) },
         "added_issues" => now_ids - old_ids, "removed_issues" => old_ids - now_ids, "moved_milestones" => moved_milestones(old, now: now, shared: old_ids & now_ids)}
      end

      def self.moved_milestones(old, now:, shared:)
        shared.filter_map do |id|
          from, to = milestone_of(old, issue: id), milestone_of(now, issue: id)
          {"issue" => id, "from" => from, "to" => to} unless from == to
        end
      end

      def self.issue_ids(canonical) = canonical["issues"].map { |i| i["id"] }
      def self.edges(canonical) = canonical["blockers"].map { |e| [e["blocker"], e["blocked"], e["required"]] }.uniq
      def self.edge_row(edge) = {"blocker" => edge[0], "blocked" => edge[1], "required" => edge[2]}.compact
      def self.milestone_of(canonical, issue:) = canonical["milestones"].find { |m| m["issue_ids"].include?(issue) }&.fetch("id", nil)

      def self.summary(result)
        blocker_lines(result) + issue_lines(result) + moved_lines(result)
      end

      def self.blocker_lines(result)
        result["new_blockers"].map { |e| "new blocker: #{e['blocker']} blocks #{e['blocked']}" } +
          result["removed_blockers"].map { |e| "blocker removed: #{e['blocker']} no longer blocks #{e['blocked']}" }
      end

      def self.issue_lines(result)
        result["added_issues"].map { |id| "issue added: #{id}" } + result["removed_issues"].map { |id| "issue removed: #{id}" }
      end

      def self.moved_lines(result)
        result["moved_milestones"].map { |m| "issue moved: #{m['issue']} from #{milestone_label(m['from'])} to #{milestone_label(m['to'])}" }
      end

      def self.milestone_label(name) = name.nil? ? "no milestone" : name

      private_class_method :write_pin, :rows, :sorted_milestones, :sorted_blockers, :diff_graphs, :moved_milestones,
                           :issue_ids, :edges, :edge_row, :milestone_of, :summary, :blocker_lines, :issue_lines, :moved_lines, :milestone_label
    end
  end
end
