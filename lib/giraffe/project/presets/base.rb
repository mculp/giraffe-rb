# frozen_string_literal: true

require_relative "../child_launcher"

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

      # An explicit retry or interrupted handoff reuses the recorded launch intent.
      def child_status(node)
        record = children[node]
        return unless record
        child = outcomes.load_child(record["child_run_id"])
        handoff(node).reconcile(child)
        observed_status(node, status: child&.state&.dig("status"))
      end

      def observed_status(node, status:)
        return if handoff(node).pending? && [nil, "queued"].include?(status)
        status || "not started"
      end

      def handoff(node) = ChildLaunch.new(project, node: node)

      def waiting(node, status:)
        launch = handoff(node)
        detail = launch.failed? ? failed_status(launch, status: status) : "is #{status}"
        {node => ["#{subject} #{detail}"]}
      end

      def failed_status(launch, status:)
        return launch.failure if ["queued", "not started"].include?(status)
        "is #{status} (#{launch.failure})"
      end

      def launch_issue(node, ticket:, overrides: nil)
        outcome = ChildLauncher.new(project, launcher: launcher).launch(node: node, ticket: ticket, kind: "issue", config_overrides: overrides)
        reasons = handoff(node).failed? ? waiting(node, status: child_status(node)) : {}
        result(decisions: [{"action" => "start_issue", "issue" => node, "milestone" => nil}], launched: [outcome], waiting_on: reasons)
      end

      def finish_project
        project.reload!.update(status: "delivered") unless project.state["status"] == "delivered"
        result
      end

      def rows(value) = Array(value).select { |row| row.is_a?(Hash) }
    end
  end
end
