# frozen_string_literal: true

require_relative "build/batch"
require_relative "build/recovery"
require_relative "build/rounds"
require_relative "build/still_red"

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
        plan = context.artifact("implementation_plan")
        units = plan.fetch("steps")
        write_batches(plan, units)
        conclude(finish_interrupted_fix(plan) || pending_final_review(plan) || Rounds.new(context, plan).call, units)
      end

      def finish_interrupted_fix(plan)
        unit, assignment = Recovery.new(context).interrupted_fix
        return unless unit
        before = git.head(worktree)
        Batch.new(context, unit, assignment).call
        exhausted_fix(plan, before) if review_fixes_done(plan) >= context.run.config["max_fix_rounds"]
      end

      # When the resumed fix exhausted max_fix_rounds, stop immediately if HEAD did not change; otherwise review once.
      def exhausted_fix(plan, before)
        raise Error, "BUILD reached its fix-round limit; the writer remains open for inspection" if git.head(worktree) == before
        index = next_review_offset
        context.run.checkpoint("pending_final_review", {"attempt" => context.attempt, "head" => git.head(worktree), "index" => index})
        run_final_review(plan, index)
      end

      def pending_final_review(plan)
        pending = context.runtime["pending_final_review"]
        return unless pending && pending["attempt"] == context.attempt && pending["head"] == git.head(worktree)
        run_final_review(plan, pending["index"])
      end

      def run_final_review(plan, index)
        reviewed = examine_candidate(plan, index)
        context.run.checkpoint("pending_final_review", nil)
        return reviewed if reviewed.passes?
        raise Error, "BUILD reached its fix-round limit; the writer remains open for inspection"
      end

      def examine_candidate(plan, index)
        head, checks = git.head(worktree), context.read_only_checks
        inputs = {"plan" => plan, "diff" => git.diff(worktree, context.base_sha), "checks" => checks}
        result = context.ask("review", inputs, unit: "review-#{index}")
        Reviewed.new(head, checks, completed_reviews(result))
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

      def write_batches(plan, units)
        return fix_publication(plan, publication_feedback) if publication_feedback
        feedback = context.runtime["verification_feedback"]
        return fix_verification(plan, feedback) if feedback
        units.each { |unit| Batch.new(context, unit.fetch("id"), {"assignment" => unit}).call }
      end

      def publication_feedback
        feedback = context.runtime["post_publication_feedback"]
        return unless feedback
        edge = context.run.events.reverse.find { |event| event["e"] == "edge" && event["to"] == "BUILD" && event["finding_id"] }
        feedback if edge&.dig("from") == feedback["node"]
      end

      def fix_publication(plan, feedback)
        Batch.new(context, "post-publication-fix", {"plan" => plan, "post_publication_feedback" => feedback}).call
      end

      # A red edge from VERIFY is one fix batch; the plan's units are already committed.
      def fix_verification(plan, feedback)
        Batch.new(context, "verification-fix", {"plan" => plan, "verification_feedback" => feedback}).call
        StillRed.new(context, feedback).call
      end

      def conclude(reviewed, units)
        raise Error, "BUILD produced no change from the base" if reviewed.candidate == context.base_sha
        # Save the completed review first so recovery can reuse its full history without another model call.
        context.put("self_review", reviewed.self_review, candidate: reviewed.candidate, perspective: "independent_review", covered: context.clause_ids)
        put_manifest(reviewed.candidate, units, reviewed.checks)
        context.finish
      end

      def resume(review)
        candidate = review.fetch("candidate_sha")
        raise Error, "saved BUILD review belongs to a different candidate" unless git.head(worktree) == candidate
        put_missing_manifest(candidate) unless context.attempted_artifact("build_manifest")
        context.finish
      end

      def put_missing_manifest(candidate)
        checks = context.read_only_checks
        raise Error, "saved BUILD candidate no longer passes checks" unless checks.all? { |check| check["exit_code"].zero? }
        put_manifest(candidate, context.artifact("implementation_plan").fetch("steps"), checks)
      end

      def put_manifest(candidate, units, checks)
        context.put("build_manifest", {"candidate_sha" => candidate, "base_sha" => context.base_sha,
                                       "steps" => units.map { |unit| unit["id"] }, "checks" => checks}, candidate: candidate, covered: context.clause_ids)
      end
    end
  end
end
