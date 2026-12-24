# frozen_string_literal: true

module Giraffe
  module Workflows
    module NodeTypes
      class Notes
        include NodeType

        def kind = "notes"
        def label = "Implementation Notes"
        def can = "Writes what the change does and the decisions behind it to the repository's context store."
        def rank = 80
        def placement = %w[DONE]
        def advisory? = true
        def call(gate) = gate.explained { run(gate) }

        def validate!(_node, validation:)
          raise Invalid, "Set context_writer in this repository's configuration first." unless validation.config.fetch("context_writer", nil)
        end

        private

        def run(gate)
          gate.begin_model_attempt
          record = Giraffe::ContextNote.new.write(gate.context, last: gate.previous&.fetch("context_note", nil))
          gate.keep("context_note" => record)
          gate.note(record)
          "Noted: #{record.fetch('title')} (#{record.dig('written', 'ref')})"
        end
      end
    end
  end
end
