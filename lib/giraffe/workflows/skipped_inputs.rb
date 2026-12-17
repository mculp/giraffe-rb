# frozen_string_literal: true

require_relative "../../pr_graph/logs/pinned_graph"

module Giraffe
  module Workflows
    # Reads an upstream artifact that may be absent only when its producing stage was skipped or removed in the
    # pinned workflow. When the producing stage was kept, a missing artifact still raises as usual.
    module SkippedInputs
      module_function

      def artifact(context, family:, stage:)
        context.artifact(family)
      rescue Error
        raise unless PrGraph::PinnedGraph.skipped?(context.run.workflow, stage)
        nil
      end

      def record(context, family:, stage:, fallback:)
        context.artifact_record(family)
      rescue Error
        raise unless PrGraph::PinnedGraph.skipped?(context.run.workflow, stage)
        context.artifact_record(fallback)
      end

      def build_plan(context)
        artifact(context, family: "implementation_plan", stage: "PLAN") ||
          {"steps" => [{"id" => "implement", "intent" => context.run.state.dig("ticket", "title") || "Implement the ticket changes"}]}
      end
    end
  end
end
