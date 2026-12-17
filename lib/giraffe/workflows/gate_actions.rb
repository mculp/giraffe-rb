# frozen_string_literal: true

module Giraffe
  module Workflows
    module GateActions
      class Approval
        def call(gate) = gate.park_for_person(extra: GateView.new(context: gate.context, record: gate.record).to_h)
      end

      class Question
        def call(gate)
          return "Answered" if gate.run.state["answers"].key?("workflow-#{gate.record['attempt_id']}")
          gate.park_for_person
        end
      end

      class Check
        def call(gate) = gate.explained { run(gate) }

        private

        def run(gate)
          command = Contract.checks(gate.run.config).fetch(gate.node["check"])
          result = gate.context.read_only_checks([command]).first
          code = gate.note(result).fetch("exit_code")
          return gate.fail_gate("Check exited with status #{code}") unless code.zero?
          "Check passed"
        end
      end

      class Review
        def call(gate) = gate.explained { gate.run_review }
      end

      class Tool
        def call(gate) = gate.explained { run(gate) }

        private

        def run(gate)
          summary, record = ToolNode.new(run: gate.run, node: gate.node, progress: gate.progress, context: gate.context).call(gate.record)
          gate.update_record(record)
          summary
        rescue ToolBlocked => blocked
          gate.blocked!(blocked)
        end
      end

      class Custom
        def call(gate) = gate.explained { run(gate) }

        private

        def run(gate)
          gate.begin_model_attempt
          result = gate.context.ask("custom", inputs: {"step" => gate.node["name"], "instruction" => gate.node["prompt"]}, unit: gate.node["id"])
          gate.note(result)
          result["summary"].to_s.strip.empty? ? "Custom step completed" : result["summary"]
        end
      end

      BY_KIND = {"approval" => Approval, "question" => Question, "check" => Check, "review" => Review, "tool" => Tool, "custom" => Custom}.freeze
      private_constant :BY_KIND

      def self.for(kind)
        action = BY_KIND[kind]
        action ? action.new : raise(Invalid, "Unknown workflow node.")
      end
    end
  end
end
