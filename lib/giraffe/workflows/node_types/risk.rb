# frozen_string_literal: true

module Giraffe
  module Workflows
    module NodeTypes
      # Runs last, so that it judges the diff the reviewer gets.
      class Risk
        include NodeType

        def kind = "risk"
        def label = "Risk Assessment"
        def can = "Tells the reviewer how risky the pull request is, in one comment and one label."
        def rank = 70
        def placement = %w[DONE]
        def advisory? = true
        def call(gate) = gate.explained { run(gate) }

        private

        def run(gate)
          gate.begin_model_attempt
          record = Giraffe::PrRisk.new.assess(gate.context, last: gate.previous&.fetch("assessment", nil))
          gate.keep("assessment" => record)
          gate.note(record)
          "Risk: #{record.fetch('level')}. #{record.fetch('verdict')}"
        end
      end
    end
  end
end
