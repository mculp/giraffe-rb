# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require_relative "../command"
require_relative "../errors"

module Giraffe
  module Eval
    # What is kept of a trial after its workspace goes: the run's journals (or vanilla transcript) and the candidate's diff.
    class Artifacts
      def initialize(out_dir, command: Command.new)
        @out_dir, @command = out_dir, command
      end

      # Failing to keep them does not undo the trial: its grade and spend still count.
      def keep(metrics, name:, base_sha:)
        save(metrics, target: File.join(out_dir, "trials", name), base_sha: base_sha)
      rescue Error, SystemCallError => e
        warn("eval_bench: could not keep #{name}: #{e.message}")
      end

      def keep_vanilla(worktree, name:, base_sha:)
        target = File.join(out_dir, "trials", name)
        FileUtils.mkdir_p(target)
        keep_diff(worktree, target: target, base_sha: base_sha)
      rescue Error, SystemCallError => e
        warn("eval_bench: could not keep #{name}: #{e.message}")
      end

      private

      attr_reader :out_dir, :command

      def save(metrics, target:, base_sha:)
        FileUtils.mkdir_p(target)
        FileUtils.cp(metrics.journal, File.join(target, "run.jsonl"))
        copy_siblings(metrics.journal, target: target)
        keep_diff(metrics.worktree, target: target, base_sha: base_sha)
      end

      # The state journal holds the calls, reviews, gate results and questions behind the row.
      def copy_siblings(journal, target:)
        dir = File.dirname(journal)
        %w[run.state.jsonl run.calls.jsonl].each do |filename|
          path = File.join(dir, filename)
          FileUtils.cp(path, File.join(target, filename)) if File.file?(path)
        end
      end

      def keep_diff(worktree, target:, base_sha:)
        return unless File.directory?(worktree)
        with_index(worktree) do |env|
          git(worktree, args: ["add", "-A"], env: env)
          write_patch(worktree, to: File.join(target, "candidate.patch"), args: [base_sha], env: env)
        end
      end

      # Streamed, since a patch can be larger than a command's captured output may be, and written here because
      # git can exit 0 after a failed write. Only a whole patch gets the final name.
      def write_patch(worktree, to:, args:, env:)
        partial = "#{to}.partial"
        stream(worktree, argv: ["git", "diff", "--cached", "--no-color", "--no-ext-diff", "--binary", *args], env: env, path: partial)
        File.rename(partial, to)
      ensure
        FileUtils.rm_f(partial)
      end

      def stream(worktree, argv:, env:, path:)
        IO.popen(env, argv, chdir: worktree) { |pipe| File.open(path, "wb") { |file| IO.copy_stream(pipe, file) } }
        raise Error, "git diff failed" unless Process.last_status.success?
      end

      # A copy of the worktree's index, so tracked files stay tracked, new files can be added, and the
      # worktree's own index is left alone.
      def with_index(worktree)
        Dir.mktmpdir("giraffe-eval-index-") do |scratch|
          copy = File.join(scratch, "index")
          FileUtils.cp(File.expand_path(git(worktree, args: ["rev-parse", "--git-path", "index"]).strip, worktree), copy)
          yield({"GIT_INDEX_FILE" => copy})
        end
      end

      def git(worktree, args:, env: {}) = command.run!(["git", *args], cwd: worktree, env: env)
    end
  end
end
