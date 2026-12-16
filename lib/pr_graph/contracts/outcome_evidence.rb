# frozen_string_literal: true

module PrGraph
  module Contracts
    class OutcomeEvidence
      def self.unique(items)
        items.uniq { |item| item.fetch("artifact_id") }.sort_by { |item| item.fetch("artifact_id") }
      end

      def initialize(artifacts)
        @artifacts = artifacts.to_h { |artifact| [artifact.fetch("artifact_id"), artifact] }
        @supports = Hash.new { |hash, key| hash[key] = [] }
        @contradictions = Hash.new { |hash, key| hash[key] = [] }
      end

      def record(impact)
        impact.fetch("clauses").each { |item| record_item(item) }
      end

      def for_clause(id, waiver:)
        positive = self.class.unique(supports[id])
        negative = self.class.unique(contradictions[id])
        record = {"state" => state(positive, negative: negative), "supports" => positive, "contradictions" => negative}
        waiver ? record.merge("state" => "waived", "waiver" => waiver) : record
      end

      private

      attr_reader :artifacts, :supports, :contradictions

      def record_item(item)
        case item.fetch("status")
        when "advanced", "unchanged" then supports[item.fetch("outcome_id")].concat(current_references(item))
        when "contradicted" then contradictions[item.fetch("outcome_id")].concat(current_references(item))
        end
      end

      def current_references(item)
        item.fetch("evidence").filter_map do |reference|
          artifact = artifacts.fetch(reference.fetch("artifact_id"))
          next unless artifact.fetch("status") == "current"

          reference.merge("node" => artifact.fetch("node"), "attempt_id" => artifact.fetch("attempt_id"))
        end
      end

      def state(positive, negative:)
        return "conflicting" if positive.any? && negative.any?
        return "covered" if positive.any?

        negative.any? ? "contradicted" : "uncovered"
      end
    end
  end
end
