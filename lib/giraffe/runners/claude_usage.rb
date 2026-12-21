# frozen_string_literal: true

require_relative "claude_tokens"

module Giraffe
  module Runners
    # A result can include several models. Never bill both the result total and its breakdown,
    # or release a reservation on the strength of a partial bill.
    class ClaudeUsage
      def initialize(doc, model:)
        @doc, @model = doc, model
        @aggregate = ClaudeTokens.new(doc["usage"])
      end

      def to_h
        report = {"cost_usd" => cost, "turns" => doc.fetch("num_turns", nil) || 0}.merge(tokens)
        report["models"] = models unless models.empty?
        report
      end

      private

      attr_reader :doc, :model, :aggregate

      def cost
        return doc["total_cost_usd"] unless doc["total_cost_usd"].nil?
        return model_total unless models.empty?
        return aggregate.estimate(model, requests: doc["num_turns"]) if doc.values_at("usage", "modelUsage").any?
        0.0 unless doc["subtype"] == "success"
      end

      def model_total
        costs = models.values.map { |row| row["cost_usd"] }
        return unless costs.all? { |amount| ModelUsage.valid_cost?(amount) }
        return if incomplete?
        costs.sum
      end

      def incomplete?
        return true if aggregate.to_h.any? { |field, count| combined.fetch(field, 0) < count }
        return false if models.one? || !estimated?
        hours = breakdown.values.map { |row| row.fetch("cacheCreationEphemeral1hInputTokens", 0) }
        !hours.all?(Integer) || !aggregate.hour_writes.is_a?(Integer) || hours.sum < aggregate.hour_writes
      end

      def estimated? = breakdown.values.any? { |row| row["costUSD"].nil? }
      def tokens = combined.merge(aggregate.to_h)

      def combined
        @combined ||= models.values.reduce({}) { |sum, row| sum.merge(ModelUsage.tokens(row)) { |_key, a, b| a + b } }
      end

      def models
        @models ||= breakdown.to_h { |name, row| [name, model_usage(name, row: row)] }
      end

      def breakdown
        rows = doc["modelUsage"]
        return rows if rows.is_a?(Hash) && !rows.empty?
        return {doc["model"] => {}} if doc["model"].is_a?(String) && !doc["model"].empty?
        {}
      end

      def model_usage(name, row:)
        return {} unless row.is_a?(Hash)
        amount = row["costUSD"]
        counts = ClaudeTokens.new((doc["usage"] if breakdown.one? && amount.nil?), row: row)
        amount = counts.estimate(row.fetch("canonicalModel", name), requests: (doc["num_turns"] if breakdown.one?)) if amount.nil?
        ModelUsage.valid_cost?(amount) ? counts.to_h.merge("cost_usd" => amount) : counts.to_h
      end
    end
  end
end
