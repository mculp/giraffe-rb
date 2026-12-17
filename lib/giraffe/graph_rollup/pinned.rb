# frozen_string_literal: true

require_relative "../project/pinned_snapshot"
require_relative "../project/scheduler"
require_relative "../workflows/contract"

module Giraffe
  class GraphRollup
    # Read-only projection of a run's pinned project snapshot: fingerprint, optional drift,
    # human-readable titles, and unstarted milestones/issues still waiting on blockers.
    class Pinned
      NOUN = {"project" => "milestone", "milestone" => "issue"}.freeze

      def initialize(loader:, current_project: nil)
        @loader, @current_project = loader, current_project
      end

      def fields(run)
        pinned = Project::PinnedSnapshot.read(run)
        return {} unless pinned
        result = {"pinned_snapshot" => pinned.slice("fingerprint", "intact")}
        result["drift"] = Project::PinnedSnapshot.drift(pinned["graph"], current: current_project) if current_project
        result
      end

      def title_for(run, node:)
        graph = graph_for(run)
        return nil unless graph
        item = (Array(graph["milestones"]) + Array(graph["issues"])).find { |row| row["id"] == node }
        item&.fetch("name", nil) || item&.fetch("title", nil)
      end

      def unstarted(run)
        graph = graph_for(run)
        return [] unless graph
        recorded = run.state.fetch("children", {}).keys
        pending_items(run, graph: graph).reject { |item| recorded.include?(item["id"]) }.map { |item| unstarted_row(run, item: item, graph: graph) }
      end

      private

      attr_reader :loader, :current_project

      def pending_items(run, graph:)
        return project_items(run, graph: graph) if run.state["kind"] == "project"
        ms = Array(graph["milestones"]).find { |m| m["id"] == run.state.dig("ticket", "id") }
        return [] unless ms
        Array(ms["issue_ids"]).map { |id| Array(graph["issues"]).find { |i| i["id"] == id } || {"id" => id} }
      end

      def project_items(run, graph:)
        mode = Workflows::Contract.project_mode(run.workflow)
        return [] if mode == "prototype"
        return Array(graph["issues"]) if mode == "stack"
        Array(graph["milestones"]) + unassigned_issues(graph)
      end

      def unassigned_issues(graph)
        assigned = Array(graph["milestones"]).flat_map { |m| Array(m["issue_ids"]) }
        Array(graph["issues"]).reject { |i| assigned.include?(i["id"]) }
      end

      def unstarted_row(run, item:, graph:)
        kind = run.state["kind"] == "project" && item.key?("issue_ids") ? "milestone" : "issue"
        waiting = blocker_text(item["id"], graph: graph) || "waiting to start"
        {"node" => item["id"], "title" => item.values_at("name", "title").compact.first, "child_run_id" => nil, "kind" => kind,
         "run_state" => "not_started", "progress" => nil, "outcome" => nil, "waiting_on" => waiting, "needs_attention" => 0}
      end

      def blocker_text(id, graph:)
        edges = Array(graph["blockers"]).select { |e| e["blocked"] == id }
        return nil if edges.empty?
        edges.map { |e| "#{e['blocker']} (requires #{e['required'].then { |r| r.nil? ? Project::Scheduler::DEFAULT_OUTCOME : r }})" }.join(", ")
      end

      def graph_for(run)
        return Project::PinnedSnapshot.read(run)&.fetch("graph", nil) if run.state["kind"] == "project"
        parent_id = run.state["parent_run_id"]
        parent = parent_id && loader.call(run, parent_id)
        parent && Project::PinnedSnapshot.read(parent)&.fetch("graph", nil)
      end
    end
  end
end
