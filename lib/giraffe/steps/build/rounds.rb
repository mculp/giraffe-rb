# frozen_string_literal: true

require_relative "batch"
require_relative "repo_checks"
require_relative "reviewed"
require_relative "round_progress"

module Giraffe
  module Steps
    class Build
      # Reviews the candidate and has what blocks it fixed, round after round, until a candidate passes. A fix that is
      # written in the last round is checked and reviewed too: only if that still blocks does running out of rounds
      # leave the writer open for inspection.
      class Rounds
        def initialize(context, plan:, batch: Batch)
          @context, @plan, @batch = context, plan, batch
        end

        # The candidate that passed, with every review it took to get there.
        def call
          rounds.times do |round|
            return reviewed if review(round).passes?
            fix(round)
          end
          final_review
        end

        private

        attr_reader :context, :plan, :batch, :reviewed

        def git = context.git
        def worktree = context.worktree
        def max_rounds = context.run.config["max_fix_rounds"]
        def fix_prefix = /\Abuild:#{Regexp.escape(context.attempt.to_s)}:fix-(\d+)/
        def fix_pattern = /\Abuild:#{Regexp.escape(context.attempt.to_s)}:fix-(\d+)\z/

        # Snapshot of this attempt's build_commits keys before this entry records any fixes of its own.
        def prior_commits = @prior_commits ||= context.runtime.fetch("build_commits", {}).keys

        def plan_keys
          return [] if context.runtime["verification_feedback"]
          plan.fetch("steps", []).map { |step| "build:#{context.attempt}:#{step['id']}" }
        end

        # Review fixes already recorded for this attempt, excluding any plan step whose id happened to look like fix-N.
        def recorded_fixes = (prior_commits.grep(fix_pattern) - plan_keys).size

        # Only the rounds the limit still allows; a run that already reached it gets one more per entry.
        def rounds = recorded_fixes >= max_rounds ? 1 : max_rounds - recorded_fixes

        # Past every existing fix-N prefix so new fixes never collide with earlier fixes or prefix a fix-N-* plan commit.
        def offset = prior_commits.filter_map { |key| key[fix_prefix, 1]&.to_i }.max&.+(1) || 0

        def final_review
          return reviewed if review(rounds).passes?
          raise Error, RoundProgress::LIMIT_REASON
        end

        # A fix that changed nothing, or a resume past recorded fixes, leaves nothing new to check or review,
        # unless the previous check run hit a transient timeout (exit 124).
        def review(round)
          head = git.head(worktree)
          @reviewed = examine(head, round: round) unless cached_review?(head)
          reviewed
        end

        def cached_review?(head) = head == reviewed&.candidate && !reviewed.timed_out?

        def examine(head, round:)
          progress.reviewing(unit: offset + round, head: head, fixes: recorded_fixes + round, limit: recorded_fixes + rounds + 1)
          checks = context.read_only_checks(RepoChecks.commands(context.run.config))
          inputs = {"plan" => plan, "diff" => git.diff(worktree, base: context.base_sha), "checks" => checks}
          result = context.ask("review", inputs: inputs, unit: "review-#{offset + round}")
          Reviewed.new(head, checks, review_history(result))
        end

        # Completed reviews for this BUILD attempt in chronological order, carried across resumes from the call ledger.
        def review_history(latest)
          kept = context.runtime.fetch("calls", {}).values.filter_map { |entry| kept_review(entry) }
          kept.empty? ? past + [latest] : kept
        end

        def kept_review(entry)
          return unless entry["role"] == "review" && entry["attempt"] == context.attempt
          output = entry["output"]
          output if output && output.fetch("questions", []).empty?
        end

        def past = reviewed ? reviewed.reviews : []
        def progress = RoundProgress.new(context)

        def fix(round)
          inputs = {"findings" => reviewed.blocking, "failed_checks" => reviewed.failed_checks}
          batch.new(context, unit: "fix-#{offset + round}", assignment: inputs).call
          progress.fixed(recorded_fixes + round + 1)
        end
      end
    end
  end
end
