# frozen_string_literal: true

module Giraffe
  module Project
    # Shared recorded-child access and result shape for project presets.
    class PresetBase
      def initialize(project, launcher:, outcomes:, pr_client: nil)
        @project, @launcher, @outcomes, @pr_client = project, launcher, outcomes, pr_client
      end

      private

      attr_reader :project, :launcher, :outcomes, :pr_client

      def result(decisions: [], launched: [], waiting_on: {})
        {"run_id" => project.id, "decisions" => decisions, "launched" => launched, "waiting_on" => waiting_on, "refused" => nil}
      end

      def children = project.reload!.state.fetch("children", {})

      def child_status(record)
        outcomes.load_child(record["child_run_id"])&.state&.dig("status")
      end

      def delivered?(record) = child_status(record) == "delivered"

      def finish_project
        project.reload!.update(status: "delivered") unless project.state["status"] == "delivered"
        result
      end

      def rows(value) = Array(value).select { |row| row.is_a?(Hash) }
    end
  end
end
