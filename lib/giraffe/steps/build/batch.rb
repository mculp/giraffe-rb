# frozen_string_literal: true

require_relative "../../protected_paths"

module Giraffe
  module Steps
    class Build
      # One commit of the writer's work: a unit of the plan, a fix for a review, or the fix VERIFY asked for. The commit's subject is the writer's summary of the round (at most 72 characters), its body a
      # `Ticket: <id> - <title>` line, and it ends with a trailer naming the batch, so that a commit a crash left behind,
      # before it could be checkpointed, is taken up rather than written twice.
      class Batch
        SUBJECT_LIMIT = 72

        def initialize(context, unit, assignment)
          @context, @unit, @assignment = context, unit, assignment
        end

        def call
          return if recorded?
          found = left_by_a_crash
          found.any? ? adopt(found) : write
        end

        private

        attr_reader :context

        def git = context.git
        def worktree = context.worktree
        def key = "build:#{context.attempt}:#{@unit}"
        def trailer = "Giraffe-Unit: #{key}"
        def recorded? = context.runtime.fetch("build_commits", {}).key?(key)
        def record(sha) = context.run.checkpoint_entry("build_commits", key, sha)

        # Past the base, because the trailer is the only trace a crash leaves of a batch it did not checkpoint.
        def left_by_a_crash
          range = "#{context.base_sha}..HEAD"
          candidates = git.call(worktree, "log", "--format=%H", "--fixed-strings", "--grep=#{trailer}", range).lines.map(&:strip)
          candidates.select { |sha| exact_trailer?(sha) }
        end

        def exact_trailer?(sha)
          git.call(worktree, "log", "-1", "--format=%(trailers:key=Giraffe-Unit,valueonly)", sha).lines.map(&:strip).include?(key)
        end

        def adopt(commits)
          raise Error, "ambiguous recovered BUILD commit" unless commits.one?
          record(commits.first)
        end

        def write
          git.clean!(worktree)
          output = ask_the_writer
          autocorrect
          record(commit(output))
        end

        def ask_the_writer
          inputs = @assignment.merge("test_plan" => context.artifact("test_plan"), "reproduction" => context.runtime["reproduction"])
          context.ask("build", inputs, writable: true, unit: @unit)
        end

        # Autocorrect belongs to BUILD; VERIFY runs it read-only and refuses any resulting mutation. What the writer
        # changed is checked before it runs, and what it changed after.
        def autocorrect
          guard_changed_paths!
          context.checks.run(worktree, context.run.config["lint"])
          guard_changed_paths!
        end

        def commit(output = nil)
          ticket = context.run.state["ticket"] || {}
          message = "#{subject(output)}\n\nTicket: #{ticket['id']} - #{ticket['title']}\n\n#{trailer}"
          git.commit(worktree, message) || git.head(worktree)
        end

        # What the writer said it did, else what the batch was for; made unique among the branch's commits so that
        # rounds that report the same thing can still be told apart.
        def subject(output)
          text = summary_line(output.is_a?(Hash) ? output["summary"] : nil) || fallback
          return shorten(text, SUBJECT_LIMIT) unless taken.include?(shorten(text, SUBJECT_LIMIT))
          suffix = " (#{@unit})"
          shorten(text, SUBJECT_LIMIT - suffix.length) + suffix
        end

        def taken = git.call(worktree, "log", "--format=%s", "#{context.base_sha}..HEAD").lines.map(&:strip)

        def summary_line(text)
          line = text.to_s.lines.map { |each| each.strip.sub(/[.:;,]+\z/, "") }.find { |each| !each.empty? }
          line && imperative(line[0].upcase + line[1..])
        end

        # Past-tense verbs the writer commonly opens with; any other first word is left as written.
        PAST = %w[Added Moved Fixed Removed Renamed Replaced Updated Changed Extracted Made Wrote Ran Kept Took Built
                  Split Handled Introduced Simplified Restored Reordered Tightened Dropped Wired Pinned].zip(
                    %w[Add Move Fix Remove Rename Replace Update Change Extract Make Write Run Keep Take Build
                       Split Handle Introduce Simplify Restore Reorder Tighten Drop Wire Pin]
                  ).to_h.freeze

        def imperative(line)
          first, rest = line.split(/\s+/, 2)
          verb = PAST.fetch(first, first)
          rest ? "#{verb} #{rest}" : verb
        end

        def fallback
          intent = summary_line(@assignment.dig("assignment", "intent")) if @assignment["assignment"].is_a?(Hash)
          return intent if intent
          return "Fix verification failures" if @unit == "verification-fix"
          round = @unit[/\Afix-(\d+)\z/, 1]
          round ? "Fix review findings (round #{round.to_i + 1})" : "Fix review findings"
        end

        def shorten(text, limit)
          return text if text.length <= limit
          cut = text[0, limit + 1]
          cut = cut.include?(" ") ? cut.sub(/\s+\S*\z/, "") : text[0, limit]
          cut.rstrip
        end

        def guard_changed_paths!
          protected_paths = ProtectedPaths.new(hooks_prefix: git.hooks_prefix(worktree))
          forbidden = protected_paths.among(git.changed_paths(worktree))
          raise Error, "BUILD changed protected files: #{forbidden.join(', ')}" if forbidden.any?
        end
      end
    end
  end
end
