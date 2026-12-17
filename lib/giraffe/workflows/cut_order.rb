# frozen_string_literal: true

require_relative "contract"

module Giraffe
  module Workflows
    # Orders nodes placed before a stage and validates cross-stage `after` links.
    class CutOrder
      def initialize(nodes:, stages:, steps:)
        @nodes, @stages, @steps = nodes, stages, steps
      end

      def order(group)
        group.each { |node| node["after"].each { |id| check_link!(node, id: id) } }
        sorted = []
        sorted << next_node(group - sorted, group: group) until sorted.size == group.size
        sorted
      end

      private

      attr_reader :nodes, :stages, :steps

      def check_link!(node, id:)
        target = nodes[id] || raise(Invalid, "Connect a node to an existing node.")
        raise Invalid, "Connect a node only to an earlier step or the same step." if stages.index(target["before"]) > stages.index(node["before"])
        return if target["before"] == node["before"] || !Contract::CONDITIONAL_STAGES.include?(target["before"])
        raise Invalid, "A step cannot wait for a step before a conditional stage from another stage."
      end

      def next_node(remaining, group:)
        pending = remaining.map { |node| node["id"] }
        remaining.find { |node| ready?(node, pending: pending, group: group) } || raise(Invalid, "These connections form a cycle.")
      end

      def ready?(node, pending:, group:)
        node["after"].all? { |id| !pending.include?(id) && (steps.include?(id) || group.any? { |other| other["id"] == id }) }
      end
    end
  end
end
