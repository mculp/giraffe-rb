# frozen_string_literal: true

require_relative "schema_fields"

module PrGraph
  module Logs
    class EventSchema
      def initialize(contract, graph:, extra_nodes: [])
        @graph = graph
        @schema = RecordSchema.new(contract, fields: fields(extra_nodes))
      end

      def validate(event, loop_edges:)
        schema.validate(event)
        validate_edge!(event, loop_edges: loop_edges) if event["e"] == "edge"
        true
      end

      def validate_payload(payload) = schema.validate_payload(payload)

      private

      attr_reader :graph, :schema

      def fields(extra_nodes)
        SchemaFields.new(types: %w[string integer number boolean null], formats: formats(extra_nodes), label: "")
      end

      def formats(extra_nodes)
        node = ->(value) { graph.nodes.include?(value) || Array(extra_nodes).include?(value) }
        {"uuid" => EventLog::UUID.method(:match?), "session" => EventLog::SESSION.method(:match?), "git_sha" => EventLog::GIT_SHA.method(:match?),
         "node" => node, "node_or_orchestrator" => ->(value) { value == "ORCHESTRATOR" || node.call(value) },
         "utc_timestamp" => ->(value) { value.end_with?("Z") && Time.iso8601(value) }}
      end

      def validate_edge!(event, loop_edges:)
        edge = event.values_at("from", "to")
        raise ContractError, "illegal graph edge #{edge.join(' -> ')}" unless graph.legal_edges.include?(edge) || loop_edges.include?(edge)
        raise ContractError, "reason must not be empty" if event["reason"].to_s.strip.empty?
      end
    end
  end
end
