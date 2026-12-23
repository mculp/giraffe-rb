# frozen_string_literal: true

require "fileutils"
require "tmpdir"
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
        File.write(File.join(target, "candidate.patch"), patch(worktree, base_sha: base_sha))
      end

      # Through an index of its own, so new files are in the patch and the worktree's index is left alone.
      def patch(worktree, base_sha:)
        Dir.mktmpdir("giraffe-eval-index-") do |scratch|
          env = {"GIT_INDEX_FILE" => File.join(scratch, "index")}
          [["read-tree", base_sha], ["add", "-A"]].each { |args| git(worktree, args: args, env: env) }
          git(worktree, args: ["diff", "--cached", "--no-color", "--no-ext-diff", "--binary", base_sha], env: env)
        end
      end

      def git(worktree, args:, env:) = command.run!(["git", *args], cwd: worktree, env: env)
    end
  end
end
