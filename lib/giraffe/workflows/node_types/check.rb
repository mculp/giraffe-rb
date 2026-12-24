# frozen_string_literal: true

module Giraffe
  module Workflows
    module NodeTypes
      class Check
        include NodeType

        def kind = "check"
        def label = "Check"
        def can = "Runs a trusted repository check."
        def rank = 40
        def placement = Contract::STAGES.drop(3)
        def fields = ["check"]
        def blocking? = true
        def call(gate) = gate.explained { run(gate) }

        def validate!(node, validation:)
          raise Invalid, "Select a trusted repository check." unless Contract.checks(validation.config).key?(node["check"])
        end

        private

        def run(gate)
          command = Contract.checks(gate.run.config).fetch(gate.node["check"])
          result = gate.context.read_only_checks([command]).first
          code = gate.note(result).fetch("exit_code")
          return gate.fail_gate("Check exited with status #{code}") unless code.zero?
          "Check passed"
        end
      end
    end
  end
end
