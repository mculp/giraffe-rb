# frozen_string_literal: true

require_relative "../tool_node"
require_relative "../tool_validation"

module Giraffe
  module Workflows
    module NodeTypes
      class Tool
        include NodeType

        def kind = "tool"
        def label = "Registered Tool"
        def can = "Runs a tool registered in the repository's trusted configuration."
        def rank = 50
        def placement = %w[VERIFY PUBLISH]
        def fields = %w[tool inputs]
        def blocking? = true
        def validate!(node, validation:) = ToolValidation.new(config: validation.config, nodes: validation.nodes).check!(node)
        def call(gate) = gate.explained { run(gate) }

        # The pinned tool version, its declared inputs, and what the nodes it reads produced for this candidate.
        def pin(node, progress:)
          inputs = node.fetch("inputs", {}).transform_values { |binding| pin_input(binding, progress: progress) }
          {"tool" => node["tool"], "version" => progress.tool_version(node["tool"]), "inputs" => inputs}
        end

        private

        def pin_input(binding, progress:)
          from = binding["from"]
          return binding["value"] unless from
          upstream = progress.recorded(from["node"])
          {"from" => from, "attempt_id" => upstream["attempt_id"], "subject" => upstream["subject"],
           "outputs_digest" => upstream.values_at("outputs_sha256", "outputs").compact.first}
        end

        def run(gate)
          summary, record = ToolNode.new(run: gate.run, node: gate.node, progress: gate.progress, context: gate.context).call(gate.record)
          gate.update_record(record)
          summary
        rescue ToolBlocked => blocked
          gate.blocked!(blocked)
        end
      end
    end
  end
end
