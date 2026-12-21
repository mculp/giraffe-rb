# frozen_string_literal: true

require_relative "../model_usage"
require_relative "../../pr_graph/claude_model"

module Giraffe
  module Runners
    # Claude reports aggregate counters in snake_case and per-model counters in camelCase.
    class ClaudeTokens
      FIELDS = {"inputTokens" => "input_tokens", "outputTokens" => "output_tokens",
                "cacheCreationInputTokens" => "cache_creation_input_tokens", "cacheReadInputTokens" => "cache_read_input_tokens"}.freeze

      def initialize(usage, row: {})
        @usage = usage.is_a?(Hash) ? usage : {}
        @row = row
        @counts = @usage.slice(*ModelUsage::TOKEN_FIELDS).merge(row.slice(*FIELDS.keys).transform_keys(FIELDS))
        @counts["cache_creation_input_tokens"] = writes.sum if split_only?
      end

      def to_h = ModelUsage.tokens(counts)
      def hour_writes = writes.last

      def estimate(model, requests:)
        return unless counts.any? && counts == to_h && writes.all? { |n| valid?(n) }
        total = counts.fetch("cache_creation_input_tokens", 0)
        return if writes.sum > total
        PrGraph::ClaudeModel.new(model).cost(buckets(total), requests: requests)
      end

      private

      attr_reader :counts, :usage, :row

      def valid?(count) = count.is_a?(Integer) && count >= 0

      def split_only?
        !counts.key?("cache_creation_input_tokens") && writes.all? { |n| valid?(n) } && writes.sum.positive?
      end

      def writes
        cache = usage["cache_creation"].is_a?(Hash) ? usage["cache_creation"] : {}
        [row.fetch("cacheCreationEphemeral5mInputTokens") { cache.fetch("ephemeral_5m_input_tokens", 0) },
         row.fetch("cacheCreationEphemeral1hInputTokens") { cache.fetch("ephemeral_1h_input_tokens", 0) }]
      end

      # Older clients gave only a combined write count. Those writes use the standard five-minute rate.
      def buckets(total)
        {input: counts.fetch("input_tokens", 0), output: counts.fetch("output_tokens", 0),
         cache_read: counts.fetch("cache_read_input_tokens", 0), cache_w5: total - hour_writes, cache_w1: hour_writes}
      end
    end
  end
end
