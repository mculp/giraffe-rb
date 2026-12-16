# frozen_string_literal: true

require "json"
require "open3"
require_relative "../workflows/progress"
require_relative "child_launcher"

module Giraffe
  module Project
    # Reconciles recorded child run states and outcomes against live child run journals.
    class Outcomes
      TERMINAL = %w[verified draft_pr delivered planned cancelled].freeze
      PARKED = %w[waiting_for_answers paused].freeze

      def initialize(project, launcher: nil, pr_adapter: nil)
        @project, @launcher = project, launcher
        @pr_adapter = pr_adapter || ->(repo, number) { gh_pr(repo, number: number) }
      end

      def collect(preview)
        @milestones, @issues = {}, {}
        project.state.fetch("children", {}).each { |node, rec| collect_child(node, record: rec, preview: preview) }
        {"milestones" => milestones, "issues" => issues}
      end

      def load_child(id)
        return nil unless id
        path = File.join(project.config["runs_dir"], id, "run.jsonl")
        File.file?(path) ? Run.load(path) : nil
      rescue Error
        nil
      end

      private

      attr_reader :project, :launcher, :pr_adapter, :milestones, :issues

      def collect_child(node, record:, preview:)
        child = load_child(record["child_run_id"])
        return issues[node] = issue_entry(project, node: node, record: record, child: child) unless milestone_ids(preview).include?(node)
        milestones[node] = {"run_id" => record["child_run_id"], "state" => milestone_state(node, child: child)}
        collect_milestone_issues(child) if child
      end

      def milestone_state(node, child:)
        return "cancelled" if child && (child.state["status"] == "cancelled" || child.cancel_requested?)
        return "failed" if project.state.dig("child_launches", node) == "failed" || child&.state&.dig("status") == "failed"
        return "running" unless child
        states = child.state.fetch("children", {}).map { |id, rec| child_state(child, node: id, child: load_child(rec["child_run_id"]), outcomes: Array(rec["outcome"])) }
        states.empty? || states.include?("running") ? "running" : (states.include?("parked") ? "parked" : "complete")
      end

      def collect_milestone_issues(milestone)
        milestone.state.fetch("children", {}).each { |node, rec| issues[node] = issue_entry(milestone, node: node, record: rec, child: load_child(rec["child_run_id"])) }
      end

      def issue_entry(parent, node:, record:, child:)
        outcomes = sync_outcomes(parent, node: node, record: record, child: child)
        {"run_id" => record["child_run_id"], "state" => child_state(parent, node: node, child: child, outcomes: outcomes), "outcomes" => outcomes}
      end

      def sync_outcomes(parent, node:, record:, child:)
        existing = Array(record["outcome"])
        return existing unless child
        derived = observed_outcomes(child, existing: existing)
        return existing if (derived - existing).empty?
        ChildLauncher.new(parent, launcher: launcher).record_outcome(node: node, outcome: derived)
      end

      def observed_outcomes(child, existing:)
        (existing + status_outcomes(child.state["status"]) + gate_outcomes(child, existing: existing)).uniq
      end

      def status_outcomes(status)
        list = []
        list << "verified" if %w[verified draft_pr delivered].include?(status)
        list << "draft_pr" if %w[draft_pr delivered].include?(status)
        list << "delivered" if status == "delivered"
        list
      end

      def gate_outcomes(child, existing:)
        view = child.coordinator.recorded_view(verify_blobs: false)
        list = []
        list << "approved" if approved_gate?(child, view: view)
        list << "merged" if !existing.include?("merged") && merged_pr?(view)
        list
      end

      def approved_gate?(child, view:)
        nodes = Array(child.workflow&.dig("nodes")).select { |n| n["kind"] == "approval" }
        return false if nodes.empty?
        progress = Workflows::Progress.new(state: child.state, graph: view.fetch("state"))
        nodes.any? { |node| progress.current(node)&.fetch("status", nil) == "completed" }
      end

      def merged_pr?(view)
        pub = view["publication"]
        return false unless pub.is_a?(Hash) && pub["number"] && matching_repo?(pub)
        live = fetch_pr(pub["number"])
        live.is_a?(Hash) && live["state"] == "MERGED" && matching_head?(live, pub: pub)
      end

      def fetch_pr(number)
        pr_adapter.call(project.config["github_repo"], number)
      rescue Error, JSON::ParserError, SystemCallError
        nil
      end

      def matching_repo?(pub) = pub["repository"].nil? || pub["repository"].casecmp?(project.config["github_repo"])
      def matching_head?(live, pub:) = live["headRefOid"].nil? || pub["head_sha"].nil? || live["headRefOid"] == pub["head_sha"]

      def gh_pr(repo, number:)
        out, _err, status = Open3.capture3("gh", "pr", "view", number.to_s, "--repo", repo, "--json", "state,headRefOid")
        status.success? ? JSON.parse(out) : nil
      end

      def child_state(parent, node:, child:, outcomes: [])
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
