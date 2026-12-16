# frozen_string_literal: true

require_relative "contract"

module Giraffe
  module Workflows
    # Each extension belongs to a cut immediately before a core stage.
    # A cut can fan out and join. Only its leaves feed the protected stage.
    class Graph
      attr_reader :steps, :dependencies, :nodes

      def initialize(form)
        @nodes = form.fetch("nodes").to_h { |node| [node["id"], node] }
        @dependencies, @steps = {}, []
        Contract.stages(form.fetch("finish")).each { |stage| wire(stage) }
        @finish = form.fetch("finish")
        generalize(edges: form.fetch("edges", []), removed: form.fetch("removed", []))
      end

      # Every stage this one transitively waits for.
      def ancestors(id, seen: [])
        dependencies.fetch(id, []).each { |dep| ancestors(dep, seen: seen << dep) unless seen.include?(dep) }
        seen
      end

      private

      attr_reader :finish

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
        ids = group.map { |node| node["id"] }
        ordered(group: group, ids: ids).each { |node| append(id: node["id"], inputs: node["after"].empty? ? inputs : node["after"]) }
        append(id: stage, inputs: ids.empty? ? inputs : ids - group.flat_map { |node| node["after"] })
      end

      def append(id:, inputs:)
        steps << id
        dependencies[id] = inputs
      end

      def ordered(group:, ids:)
        links = group.flat_map { |node| node["after"] }
        raise Invalid, "Connect nodes at the same insertion point." unless (links - ids).empty?
        sorted = []
        sorted << next_node(group - sorted) until sorted.size == group.size
        sorted
      end

      def next_node(remaining)
        pending = remaining.map { |n| n["id"] }
        remaining.find { |n| (n["after"] & pending).empty? } || raise(Invalid, "These connections form a cycle.")
      end
    end
  end
end
