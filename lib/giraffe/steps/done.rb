# frozen_string_literal: true

require_relative "post_publication"
require_relative "../retry_history"

module Giraffe
  module Steps
    # Delivers only what the graph's own gates accept: the coordinator checks, against GitHub, that the pull request,
    # its CI and its automated feedback still hold for the candidate, and that a conditional gate that ran has current
    # evidence. A conditional gate that was skipped is listed in the manifest with its reason.
    class Done < PostPublication
      GATES = %w[PUBLISH CI-WATCH BOT-FEEDBACK VALIDATE REVIEW-APP DESC-SYNC].freeze

      private

      def perform
        context.run.coordinator.verify_done(candidate)
        snapshot = context.run.coordinator.snapshot
        context.attempted_artifact("done_manifest") || record_manifest(snapshot)
        context.finish(disposition: disposition(snapshot))
      end

      def record_manifest(snapshot)
        manifest = common_fields("delivered").merge("gates" => gates(snapshot), "skipped_gates" => skipped, "retries" => RetryHistory.call(context.run.events, plan: context.run.state.dig("config", "workflow_snapshot")), "outcome_coverage" => snapshot["outcome_coverage"])
        context.put("done_manifest", content: manifest, candidate: candidate, perspective: "external_service")
      end

      def disposition(snapshot)
        excluded = snapshot.dig("outcome_context", "planned_uncovered").to_a
        clauses = snapshot.dig("outcome_coverage", "clauses").to_h.map { |id, info| clause_disposition(id, info: info, excluded: excluded) }
        {"clauses" => clauses}
      end

      def clause_disposition(id, info:, excluded:)
        return {"outcome_id" => id, "status" => "covered"} if info["state"] == "covered"
        return {"outcome_id" => id, "status" => "waived", "reason" => info.dig("waiver", "reason")} if info["state"] == "waived"
        return {"outcome_id" => id, "status" => "deliberately_excluded", "reason" => "Excluded in PLAN"} if excluded.include?(id)
        {"outcome_id" => id, "status" => "explicitly_unexamined", "reason" => "No current evidence at DONE"}
      end

      def gates(snapshot)
        current = snapshot.fetch("artifacts").select { |a| a["status"] == "current" && a["candidate_sha"] == candidate }.map { |a| a["node"] }
        GATES.select { |node| current.include?(node) }.map { |node| {"node" => node, "status" => "completed"} }
      end

      def skipped
        context.run.state.fetch("runtime").fetch("skipped_steps", {}).select { |_node, row| row["candidate_sha"].nil? || row["candidate_sha"] == candidate }.map { |node, row| row.merge("node" => node) }
      end
    end
  end
end
