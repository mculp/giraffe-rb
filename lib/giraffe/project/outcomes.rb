# frozen_string_literal: true

require_relative "child_launcher"

module Giraffe
  module Project
    # Reconciles recorded child run states and outcomes against live child run journals.
    class Outcomes
      TERMINAL = %w[verified draft_pr delivered planned cancelled].freeze
      PARKED = %w[waiting_for_answers paused].freeze

      def initialize(project, launcher: nil, pr_adapter: nil)
        @project, @launcher, @pr_adapter = project, launcher, pr_adapter
      end

      def collect(preview)
        @milestones, @issues = {}, {}
        @project.state.fetch("children", {}).each { |node, rec| collect_child(node, rec, preview) }
        {"milestones" => @milestones, "issues" => @issues}
      end

      def load_child(id)
        return nil unless id
        path = File.join(@project.config["runs_dir"], id, "run.jsonl")
        File.file?(path) ? Run.load(path) : nil
      rescue Error
        nil
      end

      private

      def collect_child(node, rec, preview)
        child = load_child(rec["child_run_id"])
        return @issues[node] = issue_entry(@project, node, rec, child) unless milestone_ids(preview).include?(node)
        @milestones[node] = {"run_id" => rec["child_run_id"], "state" => milestone_state(node, child)}
        collect_milestone_issues(child) if child
      end

      def milestone_state(node, child)
        return "failed" if @project.state.dig("child_launches", node) == "failed" || child&.state&.dig("status") == "failed"
        return "running" unless child
        states = child.state.fetch("children", {}).map { |id, rec| child_state(child, id, load_child(rec["child_run_id"]), Array(rec["outcome"])) }
        return "running" if states.empty? || states.include?("running")
        states.include?("parked") ? "parked" : "complete"
      end

      def collect_milestone_issues(milestone)
        milestone.state.fetch("children", {}).each do |node, rec|
          @issues[node] = issue_entry(milestone, node, rec, load_child(rec["child_run_id"]))
        end
      end

      def issue_entry(parent, node, rec, child)
        outcomes = sync_outcomes(parent, node, rec, child)
        {"run_id" => rec["child_run_id"], "state" => child_state(parent, node, child, outcomes), "outcomes" => outcomes}
      end

      def sync_outcomes(parent, node, rec, child)
        existing = Array(rec["outcome"])
        return existing unless child
        derived = observed_outcomes(child, existing)
        return existing if (derived - existing).empty?
        ChildLauncher.new(parent, launcher: @launcher).record_outcome(node: node, outcome: derived)
      end

      def observed_outcomes(child, existing)
        (existing + status_outcomes(child.state["status"]) + gate_outcomes(child)).uniq
      end

      def status_outcomes(status)
        list = []
        list << "verified" if %w[verified draft_pr delivered].include?(status)
        list << "draft_pr" if %w[draft_pr delivered].include?(status)
        list << "delivered" if status == "delivered"
        list
      end

      def gate_outcomes(child)
        list = []
        list << "approved" if approved_gate?(child)
        list << "merged" if merged_pr?(child)
        list
      end

      def approved_gate?(child)
        Array(child.state.dig("runtime", "workflow_gates")&.values).any? { |g| g["kind"] == "approval" && g["status"] == "completed" }
      end

      def merged_pr?(child)
        return false unless @pr_adapter
        pr = child.coordinator.recorded_view(verify_blobs: false).dig("publication", "number")
        pr && @pr_adapter.call(@project.config["github_repo"], pr)&.fetch("state", nil) == "MERGED"
      rescue Error
        false
      end

      def child_state(parent, node, child, outcomes = [])
        return "failed" if parent.state.dig("child_launches", node) == "failed"
        return "running" unless child
        return "failed" if child.state["status"] == "failed"
        return "parked" if PARKED.include?(child.state["status"]) || outcomes.include?("parked")
        TERMINAL.include?(child.state["status"]) || outcomes.include?("merged") ? "complete" : "running"
      end

      def milestone_ids(preview) = Array(preview["milestones"]).filter_map { |m| m["id"] if m.is_a?(Hash) }
    end
  end
end
