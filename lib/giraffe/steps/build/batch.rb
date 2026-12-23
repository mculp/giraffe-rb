# frozen_string_literal: true

require_relative "../../protected_paths"
require_relative "../../workflows/skipped_inputs"
require_relative "../verify/spec_audit_repair"
require_relative "bot_repairs"
require_relative "commit_subject"
require_relative "recovery"
require_relative "repo_checks"

module Giraffe
  module Steps
    class Build
      # One commit of the writer's work: a unit of the plan, a fix for a review, or the fix VERIFY asked for. The commit's subject is the writer's summary of the round (at most 72 characters), its body a
      # `Ticket: <id> - <title>` line, and it ends with a trailer naming the batch, so that a commit a crash left behind,
      # before it could be checkpointed, is taken up rather than written twice.
      class Batch
        SUBJECT_LIMIT = CommitSubject::SUBJECT_LIMIT
        TAG_LIMIT = CommitSubject::TAG_LIMIT
        PAST = CommitSubject::PAST

        def initialize(context, unit:, assignment:) = (@context, @unit, @assignment = context, unit, assignment)

        def call
          return if recorded?
          found = left_by_a_crash
          found.any? ? adopt(found) : write
        end

        private

        attr_reader :context, :unit, :assignment

        def git = context.git
        def worktree = context.worktree
        def key = "build:#{context.attempt}:#{unit}"
        def trailer = "Giraffe-Unit: #{key}"
        def recorded? = context.runtime.fetch("build_commits", {}).key?(key)
        def record(sha) = context.run.checkpoint_entry("build_commits", key: key, value: sha)

        # Past the base, because the trailer is the only trace a crash leaves of a batch it did not checkpoint.
        def left_by_a_crash
          range = "#{context.base_sha}..HEAD"
          candidates = git.call(worktree, "log", "--format=%H", "--fixed-strings", "--grep=#{trailer}", range).lines.map(&:strip)
          candidates.select { |sha| exact_trailer?(sha) }
        end

        def exact_trailer?(sha) = git.call(worktree, "log", "-1", "--format=%(trailers:key=Giraffe-Unit,valueonly)", sha).lines.map(&:strip).include?(key)

        def adopt(commits)
          raise Error, "ambiguous recovered BUILD commit" unless commits.one?
          record(commits.first)
        end

        def write
          kept = recovery.call(key)
          output = recovery.capture(key, assignment: review_fix_assignment) { ask_the_writer(kept) }
          autocorrect
          record(commit(output))
          recovery.resolve_kept(key)
        end

        def recovery = Recovery.new(context)
        def review_fix_assignment
          assignment if unit.match?(/\Afix-\d+\z/) && assignment.key?("findings") && assignment.key?("failed_checks")
        end

        def ask_the_writer(kept = nil)
          inputs = writer_inputs(kept)
          repairs = spec_audit_repairs
          refusal = repairs.empty? ? nil : Verify::SpecAuditRepair.question_refusal(repairs)
          context.ask("build", inputs: inputs, writable: true, unit: unit, refuse_questions: refusal) { |output| accept_writer(output, repairs: repairs) }
        end

        def writer_inputs(kept)
          test_plan = Workflows::SkippedInputs.artifact(context, family: "test_plan", stage: "PLAN")
          extra = {"reproduction" => context.runtime["reproduction"], "repo_checks" => RepoChecks.payload(context.run.config)}
          inputs = assignment.merge(test_plan ? {"test_plan" => test_plan} : {}).merge(extra, BotRepairs.for_writer(context.runtime, assignment: assignment))
          kept ? inputs.merge("interrupted_edits" => recovery.kept_edits(kept)) : inputs
        end

        def spec_audit_repairs = Array(assignment.dig("verification_feedback", "spec_audit_repairs"))

        def accept_writer(output, repairs:)
          raise InvalidOutput, Verify::SpecAuditRepair.noop_refusal(repairs) if repairs.any? && git.changed_paths(worktree).empty?
          output
        end

        # Autocorrect belongs to BUILD; VERIFY runs it read-only and refuses any resulting mutation. What the writer
        # changed is checked before it runs, and what it changed after.
        def autocorrect
          guard_changed_paths!
          context.checks.run(context.workdir, commands: context.run.config["lint"])
          guard_changed_paths!
        end

        def commit(output = nil)
          ticket = context.run.state.fetch("ticket", nil) || {}
          message = "#{subject(output)}\n\nTicket: #{ticket['id']} - #{ticket['title']}\n\n#{trailer}"
          git.commit(worktree, message: message) || git.head(worktree)
        end

        def subject(output)
          CommitSubject.new(unit: unit, assignment: assignment, taken: taken).for(output)
        end

        def taken = git.call(worktree, "log", "--format=%s", "#{context.base_sha}..HEAD").lines.map(&:strip)

        def guard_changed_paths!
          protected_paths = ProtectedPaths.new(hooks_prefix: git.hooks_prefix(worktree))
          forbidden = protected_paths.among(git.changed_paths(worktree))
          raise Error, "BUILD changed protected files: #{forbidden.join(', ')}" if forbidden.any?
        end
      end
    end
  end
end
