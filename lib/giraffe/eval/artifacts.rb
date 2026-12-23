# frozen_string_literal: true

require "fileutils"
require_relative "../command"

module Giraffe
  module Eval
    # What is kept of a trial after its workspace goes: the run's journal and the candidate's diff.
    class Artifacts
      def initialize(out_dir, command: Command.new)
        @out_dir, @command = out_dir, command
      end

      def keep(metrics, name:, base_sha:)
        target = File.join(out_dir, "trials", name)
        FileUtils.mkdir_p(target)
        FileUtils.cp(metrics.journal, File.join(target, "run.jsonl"))
        keep_diff(metrics.worktree, target: target, base_sha: base_sha)
      end

      private

      attr_reader :out_dir, :command

      def keep_diff(worktree, target:, base_sha:)
        return unless File.directory?(worktree)
        diff = command.capture(["git", "diff", "--no-color", "--no-ext-diff", base_sha], cwd: worktree)
        File.write(File.join(target, "candidate.patch"), diff["stdout"])
      end
    end
  end
end
