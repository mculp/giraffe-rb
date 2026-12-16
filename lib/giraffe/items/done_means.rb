# frozen_string_literal: true

module Giraffe
  module Items
    # Builds deterministic done-means statements from engine contracts and recorded requirements.
    class DoneMeans
      STAGE_CONTRACTS = {
        "TRIAGE" => "Record triage brief and outcome register clauses for the ticket.",
        "WORKTREE" => "Prepare clean isolated git worktree pinned to base commit.",
        "INVESTIGATE" => "Produce codebase and ticket investigation report.",
        "REPRODUCE" => "Confirm deterministic reproduction or record skip justification.",
        "PLAN" => "Produce coordinator-validated implementation plan and test plan.",
        "BUILD" => "Commit candidate passing checks and self-review with zero blocking findings.",
        "VERIFY" => "Pass all checks, lint, and acceptance audit on the current candidate SHA.",
        "PUBLISH" => "Push verified candidate branch and confirm draft pull request manifest.",
        "CI-WATCH" => "Observe terminal passing CI checks on the published candidate SHA.",
        "BOT-FEEDBACK" => "Resolve all blocking automated PR review feedback on current candidate.",
        "VALIDATE" => "Pass post-publication validation proof on the published candidate.",
        "REVIEW-APP" => "Pass deployed review-app scenario checks on the published candidate.",
        "DESC-SYNC" => "Sync verified pull request description and proof summary.",
        "DONE" => "Record terminal delivery manifest with all required gates passing."
      }.freeze

      def initialize(run:)
        @run = run
      end

      def for(node)
        base = node["kind"] ? gate_contract(node) : stage_contract(node["id"])
        tally = requirement_tally(node["attempts"].last)
        tally ? "#{base} (#{tally})" : base
      end

      private

      attr_reader :run

      def stage_contract(id)
        STAGE_CONTRACTS.fetch(id) { "Complete #{id} with authoritative coordinator evidence." }
      end

      def gate_contract(node)
        return approval_contract(node) if node["kind"] == "approval"
        return "Record explicit human answer before #{node['before']}." if node["kind"] == "question"
        return "Trusted check passes with exit 0 on current candidate SHA." if node["kind"] == "check"
        return "Tool #{node['tool']} completes with zero blocking regressions on current candidate SHA." if node["kind"] == "tool"
        "Review gate completes with zero blocking findings on current candidate SHA."
      end

      def approval_contract(node)
        sha = [node["candidate_sha"], run["candidate_sha"]].compact.first
        target = sha ? "candidate #{sha[0, 7]}" : "verified candidate"
        "Explicit human approval bound to #{target} before #{node['before']}."
      end

      def requirement_tally(attempt)
        rows = attempt&.fetch("requirements", nil)
        return nil unless rows.is_a?(Array) && rows.any?
        met = rows.count { |row| row["status"] == "met" }
        "#{met}/#{rows.size} requirements met"
      end
    end
  end
end
