# frozen_string_literal: true

require_relative "graph_rules"

module Giraffe
  module Workflows
    # Which effective elements came from an ancestor and which this workflow added, so the editor can label them.
    # The default workflow has no ancestor (parent is nil), so everything it holds is its own.
    module Origins
      module_function

      def call(form:, graph:, parent:)
        {"nodes" => nodes(form: form, parent: parent), "steps" => steps(graph: graph, parent: parent), "edges" => edges(graph: graph, parent: parent),
         "skips" => listed(form: form, parent: parent, key: "skips", field: "node"), "loops" => listed(form: form, parent: parent, key: "loops", field: "trigger")}
      end

      def tag(inherited) = inherited ? "inherited" : "own"

      def nodes(form:, parent:)
        form["nodes"].to_h { |node| [node["id"], tag(parent && parent["nodes"].any? { |held| held["id"] == node["id"] })] }
      end

      # Only inherited stages and links are listed; anything absent is the workflow's own. This keeps every
      # pinned snapshot, which is repeated in each journal row, small. The built-in default has empty lineage,
      # so its optional stages remain removable on direct children.
      def steps(graph:, parent:)
        return {} unless parent && parent.fetch("lineage", []).any?
        graph.steps.select { |id| parent["steps"].include?(id) }.to_h { |id| [id, "inherited"] }
      end

      def edges(graph:, parent:)
        return [] unless parent
        old = parent["dependencies"].flat_map { |to, deps| deps.map { |from| [from, to] } }
        graph.dependencies.flat_map { |to, deps| deps.map { |from| [from, to] } }.select { |pair| old.include?(pair) }
          .map { |from, to| {"from" => from, "to" => to, "origin" => "inherited"} }
      end

      def listed(form:, parent:, key:, field:)
        form.fetch(key, []).to_h { |entry| [entry[field], tag(parent && parent.fetch(key, []).any? { |held| held[field] == entry[field] })] }
      end
    end
  end
end
