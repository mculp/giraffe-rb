# frozen_string_literal: true

require_relative "contract"
require_relative "../../../scripts/pinned_graph"

module Giraffe
  module Workflows
    # What each added node waits for, read from the dependencies pinned in the plan, so an edge an author drew and a
    # stage they removed or skipped count here exactly as they do when the coordinator admits a stage.
    class Prerequisites
      def initialize(plan)
        @plan = plan
        @pinned = PrGraph::Logs::PinnedDependencies.new(plan, core: Contract::STAGES, base: Contract::DEPENDENCIES)
      end

      # The core stages that must finish before the stage this node guards.
      def stages(node) = pinned.resolve(node.fetch("before"))

      # The added nodes this one waits for.
      def nodes(node)
        waited = Array(plan.dig("dependencies", node.fetch("id")))
        plan.fetch("nodes").select { |other| waited.include?(other["id"]) }
      end

      # A node anywhere after BUILD judges a candidate, so its result belongs to that commit.
      def after_build?(node)
        reaches_build?(node.fetch("before"), seen: [])
      end

      private

      def reaches_build?(stage, seen:)
        return false if seen.include?(stage)
        seen << stage
        pinned.resolve(stage).any? { |parent| parent == "BUILD" || reaches_build?(parent, seen: seen) }
      end

      attr_reader :plan, :pinned
    end
  end
end
