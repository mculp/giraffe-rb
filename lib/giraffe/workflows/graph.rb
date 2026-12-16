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
        @stages = Contract.stages(form.fetch("finish"))
        @dependencies, @steps = {}, []
        @stages.each { |stage| wire(stage) }
      end

      private

      def wire(stage)
        inputs = Contract::DEPENDENCIES.fetch(stage)
        group = @nodes.values.select { |node| node["before"] == stage }
        ordered(group).each { |node| append(node["id"], node["after"].empty? ? inputs : node["after"]) }
        leaves = group.reject { |node| group.any? { |other| other["after"].include?(node["id"]) } }.map { |node| node["id"] }
        append(stage, leaves.empty? ? inputs : leaves)
      end

      def append(id, inputs)
        @steps << id
        @dependencies[id] = inputs
      end

      def ordered(group)
        group.each { |node| check_links!(node) }
        sorted = []
        sorted << next_node(group - sorted, group) until sorted.size == group.size
        sorted
      end

      def check_links!(node)
        node["after"].each { |id| check_link!(node, id) }
      end

      def check_link!(node, id)
        target = @nodes[id] || raise(Invalid, "Connect a node to an existing node.")
        stage = @stages.index(node["before"])
        raise Invalid, "Connect a node only to an earlier step or the same step." if @stages.index(target["before"]) > stage
        return if target["before"] == node["before"] || !Contract::CONDITIONAL_STAGES.include?(target["before"])
        raise Invalid, "A step cannot wait for a step before a conditional stage from another stage."
      end

      def next_node(remaining, group)
        pending = remaining.map { |n| n["id"] }
        remaining.find { |node| ready?(node, pending, group) } || raise(Invalid, "These connections form a cycle.")
      end

      def ready?(node, pending, group)
        node["after"].all? { |id| !pending.include?(id) && (@steps.include?(id) || group.any? { |other| other["id"] == id }) }
      end
    end
  end
end
