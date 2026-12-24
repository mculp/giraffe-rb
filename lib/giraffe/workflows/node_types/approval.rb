# frozen_string_literal: true

require_relative "../gate_view"

module Giraffe
  module Workflows
    module NodeTypes
      # Stops the run until a person decides on the exact candidate. Workflows::Approval records the decision.
      class Approval
        include NodeType

        def kind = "approval"
        def label = "Human Approval"
        def can = "Stops the run until a person explicitly approves the verified candidate."
        def rank = 10
        def fields = ["prompt"]
        def validate!(node, validation:) = validation.prompt!(node["prompt"])
        def person? = true
        def live? = true
        def call(gate) = gate.park_for_person(extra: GateView.new(context: gate.context, record: gate.record).to_h)
      end
    end
  end
end
