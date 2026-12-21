# frozen_string_literal: true

require_relative "../../build_interruptions"
require_relative "../../protected_paths"
require_relative "discard"
require_relative "interruption_context"

module Giraffe
  module Steps
    class Build
      # What a BUILD step does with a dirty tree before it writes: edits a paused batch left behind are kept (the default)
      # or, when asked, discarded. A dirty tree that no open interruption explains, or that holds paths outside the
      # recorded interruption, is refused. The choice is read from runtime["build_recovery"]["mode"], "keep" or "discard".
      class Recovery
        def initialize(context)
          @context = context
        end

        # The interruption whose edits were kept, or nil when the tree was clean or its edits were discarded.
        def call(unit_key = nil)
          dirty = git.changed_paths(worktree)
          return git.clean!(worktree) if dirty.empty?
          entry = validated_entry(unit_key, dirty: dirty)
          return git.clean!(worktree) unless entry
          mode == "discard" ? discard(entry) : entry
        end

        # A pause with edits in the tree is noted in run state, so that a resume can tell it from an unexpected dirty tree.
        # Nothing is committed or stashed, and the error goes on its way unchanged.
        # A pause on questions is noted in the very write that parks the run; a stop on max_turns or a command timeout is noted here.
        def capture(key, assignment: nil, &block)
          context.services.model.noting_park(parked_note(key, assignment: assignment), &block)
        rescue MaxTurns, CommandLimit => e
          note_interruption(key, error: e, assignment: assignment)
          raise
        end

        # Once the unit commits, the interruption is over.
        def resolve_kept(key)
          log.resolve!(key, action: "kept", resume: resume) if log.open(key)
        end

        def kept_edits(entry) = InterruptionContext.build(entry)

        # An open review-fix interruption in this attempt that must finish before Rounds checks the tree again.
        def interrupted_fix
          prefix = "build:#{context.attempt}:"
          head = git.head(worktree)
          pattern = /\A#{Regexp.escape(prefix)}fix-\d+\z/
          entry = log.open_entries.find { |item| item["unit_key"].match?(pattern) && item["head"] == head && item["assignment"] }
          [entry["unit_key"].delete_prefix(prefix), entry["assignment"]] if entry
        end

        private

        attr_reader :context

        def git = context.git
        def worktree = context.worktree
        def log = BuildInterruptions.new(context.run)
        def mode = context.runtime.dig("build_recovery", "mode") || "keep"
        # The resume that made the choice, as ResumeRecovery recorded it.
        def resume = context.runtime.dig("build_recovery", "resume")

        def parked_note(key, assignment:) = ->(runtime) { park_runtime(runtime, key: key, assignment: assignment) }

        def park_runtime(runtime, key:, assignment:)
          paths = git.changed_paths(worktree)
          return runtime if paths.empty?
          entry = log.entry(key, head: git.head(worktree), reason: "questions", edits: edits(paths, assignment: assignment))
          log.opened(runtime, key: key, entry: entry)
        end

        # A stop on max_turns is noted even with a clean tree, since a grant of turns keys off the stop itself.
        def note_interruption(key, error:, assignment:)
          reason = interruption_reason(error)
          paths = git.changed_paths(worktree)
          return if paths.empty? && reason != "max_turns"
          log.open!(key, head: git.head(worktree), reason: reason, edits: edits(paths, assignment: assignment, error: error))
        end

        def interruption_reason(error)
          return "max_turns" if error.is_a?(MaxTurns)
          error.is_a?(CommandLimit) ? "timeout" : "questions"
        end

        def edits(paths, assignment:, error: nil)
          tracked = git.call(worktree, "diff", "--no-renames", "--name-only", "-z", "HEAD", "--").split("\0")
          result = {"modified" => paths & tracked, "untracked" => paths - tracked}.merge(InterruptionContext.metadata(error))
          assignment ? result.merge("assignment" => assignment) : result
        end

        def validated_entry(unit_key, dirty:)
          entry = matching(unit_key, dirty: dirty)
          ensure_expected!(entry, dirty: dirty) if entry
          entry
        end

        def matching(unit_key, dirty:)
          return if forbidden_paths(dirty).any?
          head = git.head(worktree)
          candidates(unit_key).find { |entry| entry["head"] == head }
        end

        def candidates(unit_key)
          return [log.open(unit_key)].compact if unit_key
          prefix = "build:#{context.attempt}:"
          log.open_entries.select { |entry| entry["unit_key"].start_with?(prefix) }
        end

        def forbidden_paths(dirty) = ProtectedPaths.new(hooks_prefix: git.hooks_prefix(worktree)).among(dirty)
        def recorded_paths(entry) = Array(entry["modified"]) | Array(entry["untracked"])

        def ensure_expected!(entry, dirty:)
          extra = dirty - recorded_paths(entry)
          return if extra.empty?
          raise Error, "worktree is dirty; inspect or restore interrupted work before resuming: #{worktree} (unexpected paths: #{extra.sort.join(', ')})"
        end

        # Discards recorded interrupted worktree changes, verifies the tree is clean, and resolves the recovery log entry.
        def discard(entry)
          Discard.new(git, worktree: worktree).call(entry)
          git.clean!(worktree)
          log.resolve!(entry["unit_key"], action: "discarded", resume: resume)
          nil
        end
      end
    end
  end
end
