# frozen_string_literal: true

require_relative "contract"
require_relative "cut_order"

module Giraffe
  module Workflows
    # Each extension belongs to a cut immediately before a core stage.
    # A cut can fan out and join. Only its leaves feed the protected stage.
    class Graph
      attr_reader :steps, :dependencies, :nodes

      def initialize(form)
        @nodes, @finish = form.fetch("nodes").to_h { |node| [node["id"], node] }, form.fetch("finish")
        @stages, @dependencies, @steps = Contract.stages(@finish), {}, []
        @stages.each { |stage| wire(stage) }
        generalize(edges: form.fetch("edges", []), removed: form.fetch("removed", []))
      end

      # Every stage this one transitively waits for.
      def ancestors(id, seen: [])
        dependencies.fetch(id, []).each { |dep| ancestors(dep, seen: seen << dep) unless seen.include?(dep) }
        seen
      end

      private

      attr_reader :finish, :stages

      # Explicit form: removals bridge their prerequisites onto dependents, edges only ever add prerequisites,
      # so a required stage's own prerequisites can never be bypassed. Absent keys keep the cut form untouched.
      def generalize(edges:, removed:)
        return if edges.empty? && removed.empty?
        remove(removed)
        edges.each { |edge| connect(from: edge["from"], to: edge["to"]) }
        sort!
        reachable!
      end

      def remove(removed)
        removed.sort_by { |id| steps.index(id) || 0 }.each { |id| drop(id) if steps.include?(id) }
      end

      def drop(id)
        raise Invalid.at("#{id} cannot be removed.", location: Invalid.stage(id)) unless Contract::OPTIONAL_STAGES.include?(id)
        raise Invalid, "Move the nodes placed before #{id} first." if nodes.values.any? { |n| n["before"] == id }
        bridge = dependencies.delete(id)
        steps.delete(id)
        dependencies.transform_values! { |deps| deps.flat_map { |d| d == id ? bridge : [d] }.uniq }
      end

      def connect(from:, to:)
        edge = Invalid.edge(from: from, to: to)
        [from, to].each { |id| raise Invalid.at("Connection refers to an unknown or removed step.", location: edge) unless steps.include?(id) }
        raise Invalid.at("#{from} cannot be connected to itself.", location: edge) if from == to
        dependencies[to] = (dependencies[to] + [from]).uniq
      end

      def sort!
        @dependencies = dependencies.transform_values(&:dup)
        order = []
        order << next_ready(order) until order.size == steps.size
        @steps = order
      end

      def next_ready(order)
        steps.find { |id| !order.include?(id) && (dependencies[id] - order).empty? } || begin
          rest = steps - order
          raise Invalid.at("These connections form a cycle through #{rest.join(", ")}.", location: Invalid.stage(rest.first))
        end
      end

      def reachable!
        # Conditional gates are scheduled with the finish; policy decides at run time whether they execute.
        seen = [finish] + (Contract.gates(finish) & steps)
        seen.each { |id| seen.concat(dependencies.fetch(id, []) - seen) }
        stray = steps - seen
        raise Invalid.at("#{stray.join(", ")} cannot reach the end of the workflow.", location: Invalid.stage(stray.first)) unless stray.empty?
      end

      def wire(stage)
        inputs = Contract::DEPENDENCIES.fetch(stage)
        group = nodes.values.select { |node| node["before"] == stage }
        CutOrder.new(nodes: nodes, stages: stages, steps: steps).order(group).each { |node| append(id: node["id"], inputs: node["after"].empty? ? inputs : node["after"]) }
        leaves = group.reject { |node| group.any? { |other| other["after"].include?(node["id"]) } }.map { |node| node["id"] }
        append(id: stage, inputs: leaves.empty? ? inputs : leaves)
      end

      def append(id:, inputs:)
        steps << id
        dependencies[id] = inputs
      end
    end
  end
end
