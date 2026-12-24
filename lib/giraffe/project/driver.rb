# frozen_string_literal: true

require_relative "child_launcher"
require_relative "completion"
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
      DEFAULT_MILESTONE_LAUNCHER = ->(child, _rev, initial:) { child.activate_queued! if initial }

      def initialize(project, launcher: nil, pr_adapter: nil, pr_client: nil)
        @project, @launcher, @pr_client = project, launcher, pr_client
        @milestone_launcher = [launcher, DEFAULT_MILESTONE_LAUNCHER].compact.first
        @outcomes = Outcomes.new(project, **({launcher: launcher, pr_adapter: pr_adapter}.compact))
      end

      def tick
        preview = Preview.build(read_pinned!["graph"])
        project.activate_queued!
        preset_mode ? presets.tick(preview) : scheduled_tick(preview)
      end

      private

      attr_reader :project, :launcher, :milestone_launcher, :outcomes, :pr_client

      def presets = Presets.new(project, launcher: launcher, outcomes: outcomes, pr_client: pr_client)

      def scheduled_tick(preview)
        records = outcomes.collect(preview)
        Completion.record(project) if all_delivered?(preview, records: records["issues"])
        plan = Scheduler.decide(preview: preview, records: records, limits: limits)
        launched = plan["refused"] ? [] : dispatch_all(plan["decisions"], preview: preview)
        {"run_id" => project.id, "decisions" => plan["decisions"], "launched" => launched, "waiting_on" => blockers(plan, preview: preview), "refused" => plan["refused"]}
      end

      # Nothing was delivered for a project with no issues, so the tick says why it is not done.
      def blockers(plan, preview:)
        return plan["waiting_on"] if Array(preview["issues"]).any?
        plan["waiting_on"].merge(project.state.dig("ticket", "id") => ["the project has no issues"])
      end

      def all_delivered?(preview, records:)
        issues = Array(preview["issues"])
        issues.any? && issues.all? { |issue| (Array(records.dig(issue["id"], "outcomes")) & %w[delivered merged]).any? }
      end

      def preset_mode = Workflows::Contract.project_mode(project.workflow)

      def dispatch_all(decisions, preview:)
        project.reload!
        project.check_cancelled!
        decisions.map { |decision| dispatch(decision, preview: preview) }
      end

      def read_pinned!
        project.reload!
        project.check_cancelled!
        pinned = PinnedSnapshot.read(project) || raise(Error, "project run has no pinned snapshot")
        raise Error, "pinned project snapshot integrity mismatch" unless pinned["intact"]
        pinned
      end

      def limits = project.config.data.slice("max_active_milestones", "max_active_issues", "per_milestone_cap")

      def dispatch(decision, preview:)
        return launch_milestone(decision["milestone"], preview: preview) if decision["action"] == "start_milestone"
        launch_issue(decision["issue"], milestone_id: decision["milestone"], preview: preview)
      end

      def launch_milestone(id, preview:)
        row = Array(preview["milestones"]).find { |m| m["id"] == id } || {}
        title = row["name"].then { |value| value ? value : id }
        ticket = {"id" => id, "title" => title, "description" => "Milestone #{id}"}
        ChildLauncher.new(project, launcher: milestone_launcher).launch(node: id, ticket: ticket, kind: "milestone")
      end

      def launch_issue(id, milestone_id:, preview:)
        parent = milestone_id ? outcomes.load_child(project.reload!.state.dig("children", milestone_id, "child_run_id")) : project
        row = Array(preview["issues"]).find { |i| i["id"] == id } || {}
        title = row["title"].then { |value| value ? value : id }
        ticket = {"id" => id, "title" => title, "description" => row["description"].to_s, "url" => row["url"]}.compact
        ChildLauncher.new(parent, launcher: launcher).launch(node: id, ticket: ticket, kind: "issue")
      end
    end
  end
end
