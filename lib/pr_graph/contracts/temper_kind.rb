# frozen_string_literal: true

module PrGraph
  module Contracts
    module TemperKind
      Spec = Data.define(:name, :doc_type, :records, :extra_fields) do
        def refusal_for(record)
          "a #{name} candidate comes from #{records.join(' or ')}, not #{record.inspect}" unless records.include?(record)
        end

        def decorate(operation) = operation.merge(extra_fields.transform_values(&:dup))
        def unknown_refusal = nil
      end

      class Unknown
        def initialize(names) = (@names = names)
        def unknown_refusal = "kind must be one of #{names.join(', ')}"
        def refusal_for(_) = unknown_refusal

        private

        attr_reader :names
      end

      SPECS = {
        "approach" => Spec.new("approach", "decision", %w[implementation_plan], {}),
        "scope_cut" => Spec.new("scope_cut", "decision", %w[implementation_plan test_plan], {}),
        "declined_finding" => Spec.new("declined_finding", "decision", %w[bot_feedback self_review], {}),
        "answer" => Spec.new("answer", "decision", %w[program_answer implementation_plan], {}),
        "assumption" => Spec.new("assumption", "question", %w[triage_brief implementation_plan test_plan], {"facets" => {"status" => "open"}})
      }.freeze

      UNKNOWN = Unknown.new(SPECS.keys).freeze

      def self.for(name) = SPECS.fetch(name, UNKNOWN)
    end
  end
end
