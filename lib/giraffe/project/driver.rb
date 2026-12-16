# frozen_string_literal: true

require_relative "child_launcher"
require_relative "outcomes"
require_relative "pinned_snapshot"
require_relative "preview"
require_relative "presets"
require_relative "scheduler"

module Giraffe
  module Project
    # Reconciles recorded child run states and outcomes against the project's pinned snapshot, then launches
    # newly eligible milestone and issue runs within configured caps. Driven strictly by recorded run IDs.
    class Driver
      def initialize(project, launcher: nil, pr_adapter: nil)
        @project, @launcher = project, launcher
        @outcomes = Outcomes.new(project, launcher: launcher, pr_adapter: pr_adapter)
      end

      def tick
        preview = Preview.build(read_pinned!["graph"])
        activate_project!
        preset_mode ? Presets.new(@project, launcher: @launcher, outcomes: @outcomes).tick(preview) : scheduled_tick(preview)
      end

      def scheduled_tick(preview)
        plan = Scheduler.decide(preview: preview, records: @outcomes.collect(preview), limits: limits)
        launched = plan["refused"] ? [] : dispatch_all(plan["decisions"], preview)
        {"run_id" => @project.id, "decisions" => plan["decisions"], "launched" => launched, "waiting_on" => plan["waiting_on"], "refused" => plan["refused"]}
      end

      private

      def dispatch_all(decisions, preview)
        @project.reload!
        @project.check_cancelled!
        decisions.map { |d| dispatch(d, preview) }
      end

      def read_pinned!
        @project.reload!
        @project.check_cancelled!
        pinned = PinnedSnapshot.read(@project) || raise(Error, "project run has no pinned snapshot")
        raise Error, "pinned project snapshot integrity mismatch" unless pinned["intact"]
        pinned
      end

      def activate_project!
        @project.lock do
          @project.check_cancelled!
          @project.update(status: "running") if @project.state["status"] == "queued"
        end
      end

      def limits = @project.config.data.slice("max_active_milestones", "max_active_issues", "per_milestone_cap")
      def preset_mode = Workflows::Contract.project_mode(@project.workflow&.dig("id"))

      def dispatch(decision, preview)
        return launch_milestone(decision["milestone"], preview) if decision["action"] == "start_milestone"
        launch_issue(decision["issue"], decision["milestone"], preview)
      end

      def launch_milestone(id, preview)
        row = Array(preview["milestones"]).find { |m| m["id"] == id } || {}
        ticket = {"id" => id, "title" => row["name"] || id, "description" => "Milestone #{id}"}
        ChildLauncher.new(@project, launcher: milestone_launcher).launch(node: id, ticket: ticket, kind: "milestone")
      end

      def milestone_launcher
        @launcher || ->(child, _rev, initial:) { child.lock { child.update(status: "running") if child.state["status"] == "queued" } if initial }
      end

      def launch_issue(id, milestone_id, preview)
        parent = milestone_id ? @outcomes.load_child(@project.reload!.state.dig("children", milestone_id, "child_run_id")) : @project
        row = Array(preview["issues"]).find { |i| i["id"] == id } || {}
        ticket = {"id" => id, "title" => row["title"] || id, "description" => row["description"].to_s, "url" => row["url"]}.compact
        ChildLauncher.new(parent, launcher: @launcher).launch(node: id, ticket: ticket, kind: "issue")
      end
    end
  end
end
