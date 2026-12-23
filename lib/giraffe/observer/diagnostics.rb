# frozen_string_literal: true

require_relative "../steps/build/round_progress"
require_relative "bot_feedback_warnings"
require_relative "build_progress"
require_relative "usage_summary"

module Giraffe
  class Observer
    # Diagnostics come from the same recorded attempts as the graph, even when the event page starts later.
    class Diagnostics
      def initialize(run, state:, current_candidate: nil)
        @run, @usage = run, UsageSummary.new(run)
        @warnings = BotFeedbackWarnings.project(run, state: state, current_candidate: current_candidate)
        @warning_attempt = BotFeedbackWarnings.checkpoint_id(run) unless @warnings.empty?
        @edges = state.fetch("edges").select { |row| row["to"] == "BUILD" }
        @by_attempt = edges.to_h { |row| [row["from_attempt_id"], row] }
      end

      def annotate(graph)
        graph["nodes"].each { |node| annotate_node(node, error: graph["error"]) }
        reasons = edges.to_h { |edge| [edge["seq"], self.class.edge_reason(edge)] }
        graph["retries"].each { |row| row["reason"] = reasons.fetch(row["seq"], row["reason"]) }
      end

      def self.edge_reason(row)
        reason = row.fetch("reason", "")
        return reason[/\AThe proof command failed \(exit -?\d+\)/] || "The proof command failed" if row["from"] == "VALIDATE"
        return "The review app failed a deployment or scenario check" if row["from"] == "REVIEW-APP"
        preview = ArtifactPreview.new("verification", source: {"reason" => PrGraph::ContentScan.redact(reason)}).content
        preview&.fetch("reason", nil) || "Gate failed"
      end

      private

      attr_reader :run, :usage, :edges, :by_attempt, :warnings, :warning_attempt

      def annotate_node(node, error:)
        node["attempts"].each { |attempt| annotate_attempt(attempt) }
        latest = node["attempts"].last
        attach_usage_and_reason(node, latest: latest, error: error)
        annotate_build(node, attempt: latest, error: error) if node["id"] == "BUILD" && latest
        annotate_ci(node, attempt: latest) if node["id"] == "CI-WATCH" && latest
      end

      def attach_usage_and_reason(node, latest:, error:)
        node_usage = usage.for_node(node["id"], attempts: node["attempts"])
        node["usage"] = node_usage if node_usage
        node["reason"] = error if node["status"] == "paused" && error
        node["reason"] = latest["reason"] if node["status"] == "failed" && latest&.key?("reason")
        annotate_warnings(latest) if node["id"] == BotFeedbackWarnings::NODE
      end

      def annotate_attempt(attempt)
        id = attempt["attempt_id"]
        edge = by_attempt[id]
        attempt.merge!(edge.slice("finding_id"), "reason" => self.class.edge_reason(edge)) if edge
        sandi = run.state.dig("runtime", "sandi_checks", id)
        attempt["sandi"] = sandi if sandi
      end

      def annotate_warnings(attempt)
        return unless attempt && attempt["attempt_id"] == warning_attempt
        attempt["warnings"] = warnings["bot_feedback_warnings"] if warnings["bot_feedback_warnings"]
        attempt["timed_out_bot_reviewers"] = warnings["timed_out_bot_reviewers"] if warnings["timed_out_bot_reviewers"]
      end

      def annotate_build(node, attempt:, error:)
        progress = Steps::Build::RoundProgress.read(run, attempt: attempt["attempt_id"])
        node["build_round"] = progress if progress
        attach_build_details(node, attempt_id: attempt["attempt_id"])
        return unless node["status"] == "paused" && Steps::Build::RoundProgress::STOP_REASONS.include?(error)
        node["build_recovery"] = {"reason" => "fix_round_limit", "worktree" => local_worktree}.compact
      end

      def attach_build_details(node, attempt_id:)
        commits = BuildProgress.commits(run, attempt_id: attempt_id)
        node["build_commits"] = commits unless commits.empty?
        findings = BuildProgress.blocking_findings(run, attempt_id: attempt_id)
        node["blocking_findings"] = findings unless findings.empty?
      end

      def annotate_ci(node, attempt:)
        return unless attempt["state"] == "open"
        progress = BuildProgress.ci_progress(run, attempt_id: attempt["attempt_id"])
        node["ci_progress"] = progress if progress
      end

      def local_worktree
        File.join(run.directory, "worktree") unless Run.inspected?(run.path)
      end
    end
    private_constant :Diagnostics
  end
end
