# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require_relative "repository"

module Giraffe
  class Git < Repository
    def initialize(command: Command.new, checkout_hooks: nil)
      super(command: command)
      @checkouts = Checkouts.new(git: self, command: command, checkout_hooks: checkout_hooks)
    end

    # Checkouts run the project's own hooks unless checkout_hooks is refuse.
    def worktree(**options) = @checkouts.worktree(**options)
    def at_commit(repo, sha, &block) = @checkouts.at_commit(repo, sha, &block)

    # A separate branch holding only UI proof files, so screenshots never enter the candidate diff.
    def evidence_branch(repo, branch:, files:, message:)
      raise Error, "no evidence files to upload" if files.empty?
      call(repo, "check-ref-format", "--branch", branch)
      Dir.mktmpdir("giraffe-evidence-") { |dir| evidence_commit(repo, dir, files, {branch: branch, message: message}) }
    end

    private

    def evidence_commit(repo, dir, files, options)
      env = {"GIT_INDEX_FILE" => File.join(dir, "index")}
      run_git(repo, "read-tree", "--empty", env: env)
      files.sort.each { |path, source| stage_evidence(repo, env, path, source) }
      tree = run_git(repo, "write-tree", env: env).strip
      evidence_push(repo, tree, options)
    end

    def stage_evidence(repo, env, path, source)
      blob = call(repo, "hash-object", "-w", "--", source)
      run_git(repo, "update-index", "--add", "--cacheinfo", "100644,#{blob},#{path}", env: env)
    end

    def evidence_push(repo, tree, options)
      commit = run_git(repo, "commit-tree", tree, "-m", options.fetch(:message), env: evidence_env).strip
      run_git(repo, "-c", "core.hooksPath=/dev/null", "push", "--force", "origin", "#{commit}:refs/heads/#{options.fetch(:branch)}")
      commit
    end

    def evidence_env
      {"GIT_AUTHOR_NAME" => "Giraffe", "GIT_AUTHOR_EMAIL" => "giraffe@users.noreply.github.com",
       "GIT_COMMITTER_NAME" => "Giraffe", "GIT_COMMITTER_EMAIL" => "giraffe@users.noreply.github.com",
       "GIT_AUTHOR_DATE" => "2026-01-01T00:00:00Z", "GIT_COMMITTER_DATE" => "2026-01-01T00:00:00Z"}
    end
  end
end

require_relative "git/checkouts"
