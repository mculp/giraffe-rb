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
      end

      private

      def wire(stage)
        inputs = Contract::DEPENDENCIES.fetch(stage)
        group = @nodes.values.select { |node| node["before"] == stage }
        ids = group.map { |node| node["id"] }
        ordered(group, ids).each { |node| append(node["id"], node["after"].empty? ? inputs : node["after"]) }
        append(stage, ids.empty? ? inputs : ids - group.flat_map { |node| node["after"] })
      end

      def append(id, inputs)
        @steps << id
        @dependencies[id] = inputs
      end

      def ordered(group, ids)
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
