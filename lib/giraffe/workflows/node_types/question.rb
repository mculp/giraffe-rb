# frozen_string_literal: true

module Giraffe
  module Workflows
    module NodeTypes
      class Question
        include NodeType

        def kind = "question"
        def label = "Question"
        def can = "Asks the operator for information and continues with the answer."
        def rank = 20
        def fields = ["prompt"]
        def validate!(node, validation:) = validation.prompt!(node["prompt"])
        def person? = true

        def call(gate)
          return "Answered" if gate.run.state["answers"].key?("workflow-#{gate.record['attempt_id']}")
          gate.park_for_person
        end
      end
    end
  end
end
