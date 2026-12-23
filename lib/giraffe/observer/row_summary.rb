# frozen_string_literal: true

require_relative "selector_summary"
require_relative "../cost_split"
require_relative "../graph_rollup/pinned"
require_relative "../graph_rollup/project_fields"
require_relative "../model_usage"

module Giraffe
  class Observer
    # The cost, project and selector fields of one catalog row, worked out from the run's last state record. A part that
    # cannot be read is left out, so that damage to one part hides neither the rest of the row nor another run.
    class RowSummary
      COSTS = {"charged_usd" => "total_usd", "settled_usd" => "settled_usd", "reserved_usd" => "reserved_usd"}.freeze

      def initialize(run)
        @run = run
      end

      def fields = costs.merge(project, {"selector_summary" => readable { SelectorSummary.new(run).to_h }}).compact

      # A project's children, launched or still pending, for the catalog to count. Nil for any other run.
      def children
        return unless project?
        readable { (launched + GraphRollup::Pinned.new(loader: nil).unstarted(run)).map { |row| row.slice("child_run_id", "run_state") } }
      end

      private

      attr_reader :run

      def project? = run.state["kind"] == "project"
      def launched = run.state.fetch("children", {}).values.map { |record| {"child_run_id" => record.fetch("child_run_id")} }

      def costs
        split = readable { CostSplit.of(run) }.to_h
        COSTS.transform_values { |name| split[name] }.select { |_field, value| ModelUsage.valid_cost?(value) }
      end

      def project
        return {} unless project?
        {"project_mode" => readable { GraphRollup::ProjectFields.project_mode(run) },
         "child_launch_errors_count" => readable { GraphRollup::ProjectFields.launch_errors(run).to_h.size }}
      end

      def readable
        yield
      rescue StandardError
        nil
      end
    end
  end
end
