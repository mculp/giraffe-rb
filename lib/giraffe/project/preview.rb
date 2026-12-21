# frozen_string_literal: true

module Giraffe
  module Project
    # Previews a fetched Linear project before launch. Adapted from Program.validate_plan! and check_acyclic!
    # in scripts/program.rb, but it never raises: every blocker that points outside the project or at nothing,
    # and every cycle, is collected. Milestone membership and blocker edges stay separate; a milestone alone
    # never blocks an issue. Any missing link or cycle makes the graph unschedulable.
    class Preview
      def self.build(project) = new(project).build

      def initialize(project)
        @project = project.is_a?(Hash) ? project : {}
      end

      def build
        edges = blocker_edges
        missing = missing_links(edges)
        cycles = find_cycles(edges.select { |e| known?(e["blocker"]) && known?(e["blocked"]) })
        {"project" => project["project"], "milestones" => list("milestones"), "issues" => list("issues"),
         "blockers" => edges, "missing_links" => missing, "cycles" => cycles, "schedulable" => missing.empty? && cycles.empty?}
      end

      private

      attr_reader :project, :graph, :state, :found

      def list(key) = project[key].is_a?(Array) ? project[key] : []
      def issue_ids = @issue_ids ||= list("issues").filter_map { |i| i["id"] if i.is_a?(Hash) }
      def known?(id) = !id.nil? && issue_ids.include?(id)
      def blocker_edges = list("blockers").select { |e| e.is_a?(Hash) }.uniq
      def missing_links(edges) = edges.flat_map { |edge| edge_missing(edge) }.uniq

      def edge_missing(edge)
        %w[blocker blocked].filter_map { |side| missing_entry(edge, side: side) }
      end

      def missing_entry(edge, side:)
        id = edge[side]
        return if known?(id)
        other = edge[side == "blocker" ? "blocked" : "blocker"]
        {"issue" => other, "reference" => id, "side" => side, "reason" => id.nil? ? "unresolved reference" : "#{id} is outside the project"}
      end

      def find_cycles(edges)
        @graph = dependency_graph(edges)
        @state, @found = {}, []
        graph.each_key { |id| visit(id, path: []) }
        found.uniq { |cycle| cycle[0...-1].sort }
      end

      def dependency_graph(edges)
        edges.each_with_object(Hash.new { |h, k| h[k] = [] }) { |edge, map| map[edge["blocked"]] << edge["blocker"] }
      end

      def visit(id, path:)
        return found << (path[path.index(id)..] + [id]) if state[id] == :visiting
        return if state[id] == :done
        state[id] = :visiting
        graph.fetch(id, []).each { |parent| visit(parent, path: path + [id]) }
        state[id] = :done
      end
    end
  end
end
