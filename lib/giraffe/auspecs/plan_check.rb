# frozen_string_literal: true

require_relative "fallback"

module Giraffe
  module Auspecs
    # Decides whether a plan may narrow this candidate's run. Every rule raises a Fallback, so a plan that reaches
    # the end has passed all of them.
    class PlanCheck
      def initialize(plan, expected:, audit:)
        @plan, @expected, @audit = plan, expected, audit
      end

      def call
        narrowed!
        current!
        inventoried!
        complete!
      end

      private

      attr_reader :plan, :expected, :audit

      def narrowed!
        codes = plan.causes.map { |cause| cause.is_a?(Hash) ? cause["code"] : cause }.uniq
        refuse("plan_full", detail: "the planner chose the full suite (#{codes.join(', ')})") if plan.mode == "full"
        refuse("plan_unsupported", detail: "unknown plan mode #{plan.mode}") unless plan.mode == "selected"
        refuse("plan_malformed", detail: "a narrowed plan lists fallback causes") unless plan.causes.empty?
      end

      # A plan that names a moving ref or the worktree mode was not pinned to this candidate.
      def current!
        refuse("base_mismatch", detail: "the plan was made for another base") unless plan.refs["base"] == expected.fetch("base")
        refuse("candidate_mismatch", detail: "the plan was made for another candidate") unless plan.refs["head"] == expected.fetch("head")
        refuse("candidate_mismatch", detail: "the plan is not pinned to a commit") unless plan.refs["mode"] == "commit"
      end

      def inventoried!
        refuse("inventory_mismatch", detail: "the plan counts #{plan.total} checks, the audit #{audit.size}") unless plan.total == audit.size
        refuse("inventory_mismatch", detail: "a selected check is not in the audit") unless plan.checks.all? { |row| audit.listed?(row) }
        refuse("inventory_mismatch", detail: "a check is selected twice") unless ids.uniq == ids
      end

      def complete!
        refuse("selection_empty", detail: "the plan selects no checks") if ids.empty?
        missing = audit.always_run - ids
        refuse("required_missing", detail: "the plan leaves out always-run #{missing.join(', ')}") if missing.any?
      end

      def ids = plan.checks.map { |row| row["id"] }
      def refuse(code, detail:) = raise(Fallback.build(code, detail: detail))
    end
  end
end
