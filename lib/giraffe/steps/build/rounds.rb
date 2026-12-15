# frozen_string_literal: true

require_relative "batch"
require_relative "reviewed"

module Giraffe
  module Steps
    class Build
      # Reviews the candidate and has what blocks it fixed, round after round, until a candidate passes. A fix that is
      # written in the last round is checked and reviewed too: only if that still blocks does running out of rounds
      # leave the writer open for inspection.
      class Rounds
        def initialize(context, plan)
          @context, @plan = context, plan
        end

        # The candidate that passed, with every review it took to get there.
        def call
          rounds.times do |round|
            return @reviewed if review(round).passes?
            fix(round)
          end
          final_review
        end

        private

        attr_reader :context

        def git = context.git
        def worktree = context.worktree
        def max_rounds = context.run.config["max_fix_rounds"]
        def fix_pattern = /\Abuild:#{Regexp.escape(context.attempt.to_s)}:fix-(\d+)\z/

        # Snapshot of this attempt's fix-N keys before this entry records any of its own.
        def prior_fixes = @prior_fixes ||= context.runtime.fetch("build_commits", {}).keys.grep(fix_pattern)

        def plan_keys
          return [] if context.runtime["verification_feedback"]
          @plan.fetch("steps", []).map { |step| "build:#{context.attempt}:#{step['id']}" }
        end

        # Review fixes already recorded for this attempt, excluding any plan step whose id happened to look like fix-N.
        def recorded_fixes = (prior_fixes - plan_keys).size

        # Only the rounds the limit still allows; a run that already reached it gets one more per entry.
        def rounds = recorded_fixes >= max_rounds ? 1 : max_rounds - recorded_fixes

        # Next unused fix-N index so new fixes never collide with earlier fixes or a fix-N plan step.
        def offset = prior_fixes.map { |key| key[fix_pattern, 1].to_i }.max&.+(1) || 0

        def final_review
          return @reviewed if review(rounds).passes?
          raise Error, "BUILD reached its fix-round limit; the writer remains open for inspection"
        end

        # A fix that changed nothing, or a resume past recorded fixes, leaves nothing new to check or review.
        def review(round)
          head = git.head(worktree)
          @reviewed = examine(head, round) unless head == @reviewed&.candidate
          @reviewed
        end

        def examine(head, round)
          checks = context.read_only_checks
          inputs = {"plan" => @plan, "diff" => git.diff(worktree, context.base_sha), "checks" => checks}
          Reviewed.new(head, checks, past + [context.ask("review", inputs, unit: "review-#{offset + round}")])
        end

        def past = @reviewed ? @reviewed.reviews : []

        def fix(round)
          inputs = {"findings" => @reviewed.blocking, "failed_checks" => @reviewed.failed_checks}
          Batch.new(context, "fix-#{offset + round}", inputs).call
        end
      end
    end
  end
end
