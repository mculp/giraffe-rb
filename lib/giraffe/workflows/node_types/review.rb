# frozen_string_literal: true

require_relative "../gate_review"

module Giraffe
  module Workflows
    module NodeTypes
      class Review
        include NodeType

        def kind = "review"
        def label = "Review"
        def can = "Runs a model review of the candidate with optional model and budget."
        def rank = 30
        def placement = %w[VERIFY PUBLISH]
        def fields = %w[prompt model budget]
        def blocking? = true
        def call(gate) = gate.explained { gate.run_review }

        # A review takes the options a model stage declares, within the same limits.
        def validate!(node, validation:)
          validation.prompt!(node["prompt"])
          fields.each { |key| validation.declared!(node: "PLAN", key: key, value: node[key]) if node.key?(key) }
        end
      end
    end
  end
end
