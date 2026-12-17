# frozen_string_literal: true

require_relative "build/batches"
require_relative "build/recovery"
require_relative "build/repo_checks"
require_relative "build/rounds"
require_relative "../workflows/skipped_inputs"

module Giraffe
  module Steps
    # BUILD: the writer's edits as commits, then rounds of review until a candidate passes. A candidate whose review
    # was saved before a crash is not reviewed again, only checked and handed on.
    class Build
      def call(context)
        @context = context
        Recovery.new(context).call
        saved = context.attempted_artifact("self_review")
        saved ? resume(saved) : build
      end

      private

      attr_reader :context

      def git = context.git
      def worktree = context.worktree

      def build
        plan = Workflows::SkippedInputs.build_plan(context)
        Batches.new(context).call(plan)
        conclude(finish_interrupted_fix(plan) || pending_final_review(plan) || Rounds.new(context, plan: plan).call, units: plan.fetch("steps"))
      end

      def finish_interrupted_fix(plan)
        unit, assignment = Recovery.new(context).interrupted_fix
        return unless unit
        before = git.head(worktree)
        Batch.new(context, unit: unit, assignment: assignment).call
        checkpoint_resumed_fix(plan, before: before)
      end

      def checkpoint_resumed_fix(plan, before:)
        fixes = review_fixes_done(plan)
        RoundProgress.new(context).fixed(fixes)
        exhausted_fix(plan, before: before) if fixes >= context.run.config["max_fix_rounds"]
      end

      # When the resumed fix exhausted max_fix_rounds, stop immediately if HEAD did not change; otherwise review once.
      def exhausted_fix(plan, before:)
        raise Error, RoundProgress::LIMIT_REASON if git.head(worktree) == before
        index = next_review_offset
        context.run.checkpoint("pending_final_review", value: {"attempt" => context.attempt, "head" => git.head(worktree), "index" => index})
        run_final_review(plan, index: index)
      end

      def pending_final_review(plan)
        pending = context.runtime["pending_final_review"]
        return unless pending && pending["attempt"] == context.attempt && pending["head"] == git.head(worktree)
        run_final_review(plan, index: pending["index"])
      end

      def run_final_review(plan, index:)
        reviewed = examine_candidate(plan, index: index)
        context.run.checkpoint("pending_final_review", value: nil)
        return reviewed if reviewed.passes?
        raise Error, RoundProgress::LIMIT_REASON
      end

      def examine_candidate(plan, index:)
        head = git.head(worktree)
        checkpoint_final_review(plan, index: index, head: head)
        checks = context.read_only_checks(RepoChecks.commands(context.run.config))
        result = ask_final_review(plan, index: index, checks: checks)
        Reviewed.new(head, checks, completed_reviews(result))
      end

      def checkpoint_final_review(plan, index:, head:)
        fixes = review_fixes_done(plan)
        RoundProgress.new(context).reviewing(unit: index, head: head, fixes: fixes, limit: fixes + 1)
      end

      def ask_final_review(plan, index:, checks:)
        inputs = {"plan" => plan, "diff" => git.diff(worktree, base: context.base_sha), "checks" => checks}
        context.ask("review", inputs: inputs, unit: "review-#{index}")
      end

      def completed_reviews(latest)
        kept = context.runtime.fetch("calls", {}).values.filter_map { |entry| review_output(entry) }
        kept.empty? ? [latest] : kept
      end

      def review_output(entry)
        return unless entry["role"] == "review" && entry["attempt"] == context.attempt
        output = entry["output"]
        output if output && output.fetch("questions", []).empty?
      end

      def review_fixes_done(plan)
        pattern = /\Abuild:#{Regexp.escape(context.attempt.to_s)}:fix-(\d+)\z/
        plan_keys = context.runtime["verification_feedback"] ? [] : plan.fetch("steps", []).map { |step| "build:#{context.attempt}:#{step['id']}" }
        (context.runtime.fetch("build_commits", {}).keys.grep(pattern) - plan_keys).size
      end

      def next_review_offset
        prefix = /\Abuild:#{Regexp.escape(context.attempt.to_s)}:fix-(\d+)/
        context.runtime.fetch("build_commits", {}).keys.filter_map { |key| key[prefix, 1]&.to_i }.max&.+(1) || 0
      end

      def conclude(reviewed, units:)
        raise Error, "BUILD produced no change from the base" if reviewed.candidate == context.base_sha
        # Save the completed review first so recovery can reuse its full history without another model call.
        context.put("self_review", content: reviewed.self_review, candidate: reviewed.candidate, perspective: "independent_review", covered: context.clause_ids)
        put_manifest(reviewed.candidate, units: units, checks: reviewed.checks)
        context.finish
      end

      def resume(review)
        candidate = review.fetch("candidate_sha")
        raise Error, "saved BUILD review belongs to a different candidate" unless git.head(worktree) == candidate
        put_missing_manifest(candidate) unless context.attempted_artifact("build_manifest")
        context.finish
      end

      def put_missing_manifest(candidate)
        checks = context.read_only_checks(RepoChecks.commands(context.run.config))
        raise Error, "saved BUILD candidate no longer passes checks" unless checks.all? { |check| check["exit_code"].zero? }
        put_manifest(candidate, units: Workflows::SkippedInputs.build_plan(context).fetch("steps"), checks: checks)
      end

      def put_manifest(candidate, units:, checks:)
        context.put("build_manifest", content: {"candidate_sha" => candidate, "base_sha" => context.base_sha,
                                       "steps" => units.map { |unit| unit["id"] }, "checks" => checks}, candidate: candidate, covered: context.clause_ids)
      end
    end
  end
end
