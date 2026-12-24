# frozen_string_literal: true

module Giraffe
  module Workflows
    module NodeTypes
      class Custom
        include NodeType

        def kind = "custom"
        def label = "Custom Step"
        def can = "Runs a read-only model step with your instructions and records its summary."
        def rank = 60
        def placement = Contract::STAGES.drop(2)
        def fields = ["prompt"]
        def validate!(node, validation:) = validation.prompt!(node["prompt"])
        def call(gate) = gate.explained { run(gate) }

        private

        def run(gate)
          gate.begin_model_attempt
          result = gate.context.ask("custom", inputs: {"step" => gate.node["name"], "instruction" => gate.node["prompt"]}, unit: gate.node["id"])
          gate.note(result)
          result["summary"].to_s.strip.empty? ? "Custom step completed" : result["summary"]
        end
      end
    end
  end
end
