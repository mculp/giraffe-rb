# frozen_string_literal: true

require_relative "../workflows/contract"

module Giraffe
  class GraphView
    # Derives run_state, human-readable reason, and sanitized status/blocked_reasons for every node row in a GraphView.
    class NodeScope
      RUNNING = %w[active waiting_for_answers paused cancelled].freeze
      RETIRED_REASON = "retired legacy node; BUILD's own self_review output is the review evidence"

      def initialize(run) = @run = run

      def apply(row)
        state, reason = scope_of(row)
        row = normalize_removed(row).merge("run_state" => state, "reason" => reason)
        row = row.merge("retired" => true) if retired?(row)
        row["id"] == "BUILD" ? row.merge("review_evidence" => row["artifacts"].select { |a| a["family"] == "self_review" }) : row
      end

      def sanitize_blocked(rows)
        excluded = excluded_stages(rows)
        return rows if excluded.empty?
        rows.map { |row| scrub_row(row, excluded: excluded) }
      end

      private

      attr_reader :run

      def retired?(row) = row["id"] == "SELF-REVIEW" || row["status"] == "retired"
      def removed_stages = Array(run.workflow&.dig("removed"))
      def removed?(row) = !row["kind"] && removed_stages.include?(row["id"])

      def normalize_removed(row)
        return row.merge("status" => "out_of_scope", "blocked_reasons" => []) if removed?(row)
        row["status"] == "skipped" ? row.merge("blocked_reasons" => []) : row
      end

      def scope_of(row)
        return [nil, RETIRED_REASON] if retired?(row) && row["attempts"].empty?
        return ["out_of_scope", "#{row['id']} was removed from this workflow"] if removed?(row)
        return ["running", "attempt in progress"] if RUNNING.include?(row["status"])
        return ["failed", "pull request publication could not be confirmed"] if row["status"] == "unconfirmed"
        started_scope(row) || unstarted(row)
      end

      def started_scope(row)
        return ["skipped", row.dig("skip", "reason")] if row["status"] == "skipped"
        return ["completed", "result recorded"] if row["status"] == "completed"
        ["failed", row.dig("attempts", -1, "reason") || "attempt failed"] if row["status"] == "failed"
      end

      def unstarted(row)
        finish = run.workflow&.fetch("finish", nil) || "PUBLISH"
        return out_of_scope(row, finish: finish) if outside?(row, finish: finish)
        return ["pending", "ready for the runner"] if row["status"] == "runnable"
        ["pending", pending_reason(row)]
      end

      def pending_reason(row, excluded: [])
        Array(row["blocked_reasons"]).first || "waiting for #{(Array(row['dependencies']) - excluded).join(' + ')}"
      end

      def out_of_scope(row, finish:)
        return ["out_of_scope", "#{row['id']} is not scheduled by this workflow"] unless Workflows::Contract::STAGES.include?(row["id"])
        ["out_of_scope", "finish at #{finish == 'PUBLISH' ? 'draft' : finish.downcase}: this run ends before #{row['id']}"]
      end

      def outside?(row, finish:)
        !row["kind"] && !Workflows::Contract.stages(finish).include?(row["id"])
      end

      def excluded_stages(rows)
        skipped = rows.select { |r| r["status"] == "skipped" || r["run_state"] == "skipped" }.map { |r| r["id"] }
        (removed_stages + skipped + run.state.fetch("runtime", {}).fetch("skipped_steps", {}).keys).uniq
      end

      def scrub_row(row, excluded:)
        reasons = excluded.include?(row["id"]) ? [] : filter_reasons(row["blocked_reasons"], excluded: excluded)
        updated = row.merge("blocked_reasons" => reasons)
        return updated unless updated["run_state"] == "pending" && updated["status"] != "runnable"
        updated.merge("reason" => pending_reason(updated, excluded: excluded))
      end

      def filter_reasons(reasons, excluded:)
        Array(reasons).filter_map { |text| scrub_reason(text, excluded: excluded) }
      end

      def scrub_reason(text, excluded:)
        return scrub_waiting(text, excluded: excluded) if text.start_with?("Waiting for ")
        return nil if excluded.any? { |stage| mentions_stage?(text, stage: stage) }
        text
      end

      def scrub_waiting(text, excluded:)
        remaining = text.delete_prefix("Waiting for ").split(" + ").reject { |part| excluded.include?(part) }
        remaining.empty? ? nil : "Waiting for #{remaining.join(' + ')}"
      end

      def mentions_stage?(text, stage:)
        text.match?(/(?<![A-Z0-9_-])#{Regexp.escape(stage)}(?![A-Z0-9_-])/)
      end
    end
    private_constant :NodeScope
  end
end
