# frozen_string_literal: true

require "set"
require_relative "errors"

module PrGraph
  module Logs
    class EventGraph
      LOOP_EXITS = %w[trigger_passes checks_pass no_open_findings approval_granted].freeze

      def initialize(graph)
        @graph = graph
      end

      def nodes = graph.fetch("nodes")
      def legal_edges = @legal_edges ||= graph.fetch("legal_edges").to_set

      def validate!
        raise ContractError, "graph nodes must be unique" unless nodes.uniq == nodes
        validate_dependencies!
        graph.fetch("conditional_gates").each { |node, gates| validate_gates!(node, gates: gates) }
        graph.fetch("legal_edges").each { |edge| validate_edge!(edge) }
      end

      def declared_loops(plan)
        loops = plan.is_a?(Hash) ? plan["loops"] : nil
        Array(loops).select { |entry| valid_loop?(entry, plan: plan) }
      end

      # Every added node may hold an attempt; only a blocking one may send the run back to BUILD.
      def added_nodes(plan) = plan_nodes(plan).map { |node| node["id"] }

      def added_repair_edges(plan)
        blocking_nodes(plan).select { |node| downstream?(node["before"], of: "BUILD") }.map { |node| [node["id"], "BUILD"] }
      end

      private

      attr_reader :graph

      def validate_dependencies!
        dependencies = graph.fetch("dependencies")
        raise ContractError, "dependency keys must exactly match graph nodes" unless dependencies.keys.to_set == nodes.to_set
        dependencies.each { |node, deps| reject_unknown!(deps, label: "#{node} has unknown dependencies") }
      end

      def reject_unknown!(values, label:)
        unknown = values - nodes
        raise ContractError, "#{label}: #{unknown.join(', ')}" if unknown.any?
      end

      def validate_gates!(node, gates:)
        raise ContractError, "conditional gate target #{node} is unknown" unless nodes.include?(node)
        gates.each { |gate| validate_gate!(gate) }
      end

      def validate_gate!(gate)
        raise ContractError, "conditional gate node #{gate['node']} is unknown" unless nodes.include?(gate["node"])
        raise ContractError, "conditional gate must name its condition" if gate["when"].to_s.empty?
      end

      def validate_edge!(edge)
        raise ContractError, "legal edge must contain two nodes" unless edge.is_a?(Array) && edge.length == 2
        reject_unknown!(edge, label: "legal edge contains unknown nodes")
      end

      def plan_nodes(plan)
        return [] unless plan.is_a?(Hash)

        Array(plan["nodes"]).select { |node| node.is_a?(Hash) && node["id"].is_a?(String) }
      end

      def blocking_nodes(plan)
        nodes = plan_nodes(plan)
        return [] if nodes.empty?

        require_relative "../../giraffe/workflows/contract"
        nodes.select { |node| Giraffe::Workflows::NodeTypes.blocking?(node["kind"]) }
      end

      def valid_loop?(entry, plan:)
        return false unless entry.is_a?(Hash) && entry["target"] == "BUILD"
        return false if %w[BUILD DONE].include?(entry["trigger"]) || !positive_limit?(entry["retries"])
        return false unless LOOP_EXITS.include?(entry["exit"])

        loop_downstream?(entry["trigger"], plan: plan)
      end

      def positive_limit?(limit) = limit.is_a?(Integer) && limit.positive?

      def loop_downstream?(trigger, plan:)
        return downstream?(trigger, of: "BUILD") if nodes.include?(trigger)

        added = blocking_nodes(plan).find { |node| node["id"] == trigger }
        added && downstream?(added["before"], of: "BUILD")
      end

      def downstream?(node, of:, seen: Set.new)
        graph.fetch("dependencies").fetch(node, []).any? do |dep|
          dep == of || (seen.add?(dep) && downstream?(dep, of: of, seen: seen))
        end
      end
    end
  end
end
