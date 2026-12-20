# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require_relative "command_exec"

module GiraffeAbBench
  # Manages isolated temporary git worktrees pinned to a commit SHA and cleans them up safely.
  class Worktree
    GIT_ENV = {"GIT_TERMINAL_PROMPT" => "0", "GIT_CONFIG_GLOBAL" => "/dev/null"}.freeze

    def initialize(repo_root:, exec: CommandExec.new)
      @repo_root, @exec = repo_root, exec
    end

    def with_checkout(sha:, prefix: "ab-bench")
      root = Dir.mktmpdir(prefix)
      path = add!(path: File.join(root, "wt"), sha: sha)
      yield path
    ensure
      cleanup(root: root, path: path) if root
    end

    def overlay_files(worktree:, sha:, paths:)
      paths.each do |rel|
        dest = File.join(worktree, rel)
        FileUtils.mkdir_p(File.dirname(dest))
        File.binwrite(dest, git_show!(sha: sha, path: rel))
      end
    end

    def diff_lines(worktree:)
      diff_text(worktree: worktree).lines.count { |line| changed_line?(line) }
    end

    def diff_text(worktree:)
      git!(["diff", "--no-color", "HEAD"], cwd: worktree)
    end

    private

    attr_reader :repo_root, :exec

    def add!(path:, sha:)
      git!(["worktree", "add", "--detach", path, sha], cwd: repo_root)
      path
    end

    def cleanup(root:, path:)
      exec.capture(["git", "worktree", "remove", "--force", path], cwd: repo_root, env: GIT_ENV, options: {timeout: 30}) if path && File.exist?(path)
      FileUtils.rm_rf(root)
    end

    def git_show!(sha:, path:)
      git!(["show", "#{sha}:#{path}"], cwd: repo_root)
    end

    def git!(args, cwd:)
      res = exec.capture(["git", *args], cwd: cwd, env: GIT_ENV, options: {timeout: 30})
      raise "git #{args.join(' ')} failed: #{res.stderr}" unless res.status.zero?
      res.stdout
    end

    def changed_line?(line)
      (line.start_with?("+") && !line.start_with?("+++")) || (line.start_with?("-") && !line.start_with?("---"))
    end
  end
end
