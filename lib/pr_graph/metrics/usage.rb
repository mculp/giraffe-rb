# frozen_string_literal: true

module PrGraph
  module Metrics
    class Usage
      PRICING = [
        [/fable-5|mythos/,                    {in: 10.0, out: 50.0}],
        [/opus-5|opus-4-8|opus-4-7|opus-4-6/, {in: 5.0,  out: 25.0}],
        [/opus/,                              {in: 15.0, out: 75.0}],
        [/sonnet-5/,                          {in: 2.0,  out: 10.0}],
        [/sonnet/,                            {in: 3.0,  out: 15.0}],
        [/haiku-4-5/,                         {in: 1.0,  out: 5.0}],
        [/haiku/,                             {in: 0.8,  out: 4.0}]
      ].freeze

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
          rate = PRICING.find { |pattern, _| model.to_s.match?(pattern) }&.last
          priced(rate) if rate
        end

        private

        def priced(rate)
          (tokens[:input] * rate[:in] + tokens[:cache_w5] * rate[:in] * 1.25 +
            tokens[:cache_w1] * rate[:in] * 2.0 + tokens[:cache_read] * rate[:in] * 0.1 + tokens[:output] * rate[:out]) / 1_000_000.0
        end
      end
    end
  end
end
