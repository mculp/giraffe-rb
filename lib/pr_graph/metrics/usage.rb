# frozen_string_literal: true

require_relative "../claude_model"

module PrGraph
  module Metrics
    class Usage
      TOKEN_FIELDS = %i[input cache_w5 cache_w1 cache_read output].freeze

      def initialize(events)
        @rows = events.select { |event| event["e"] == "usage" }.map { |event| Row.new(event) }
      end

      def without_tokens = rows.reject(&:counted?).map(&:event)

      def by_node
        rows.select(&:counted?).group_by(&:node).map { |node, group| summarize(node, group: group) }
      end

      private

      attr_reader :rows

      def summarize(node, group:)
        models = Hash.new(0)
        group.each { |row| models[row.model] += row.calls }
        tokens = TOKEN_FIELDS.to_h { |field| [field, group.sum { |row| row.tokens.fetch(field) }] }
        {node: node, agents: group.size, cost: group.reduce(0.0) { |total, row| total + (row.cost || 0) }, tokens: tokens,
         models: models, unpriced: group.select { |row| row.cost.nil? }.map(&:model).uniq}
      end

      class Row
        attr_reader :event

        def initialize(event)
          @event = event
          @tokens = TOKEN_FIELDS.to_h { |field| [field, event.fetch(field.to_s, 0).to_i] }
        end

        attr_reader :tokens

        def counted? = tokens.values.sum.positive?
        def model = event.fetch("model", nil) || "unknown"
        def node = event.fetch("node", nil) || "UNATTRIBUTED"
        def calls = event.fetch("calls", 0).to_i

        def cost
          charged = event["charged_cents"]
          return charged.to_f / 100.0 unless charged.nil?
          ClaudeModel.new(model).cost(tokens, requests: calls)
        end
      end
    end
  end
end
