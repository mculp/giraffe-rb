# frozen_string_literal: true

require_relative "../branch_name"
require_relative "../git"

module Giraffe
  module Project
    StackRange = Data.define(:base, :head)

    class RebaseConflict < Error
      def code = "rebase_conflicts"
    end

    class StaleStackHead < Error
      def code = "stale_remote_head"
    end

    # Detached replay needs no project setup. Suppress hooks for the entire checkout lifecycle,
    # including add/remove inside Git#at_commit, without changing the run's own checkout policy.
    class StackGitCommand
      def initialize(command: Command.new) = @command = command

      def run!(argv, **options) = command.run!(without_hooks(argv), **options)
      def capture(argv, **options) = command.capture(without_hooks(argv), **options)

      private

      attr_reader :command

      def without_hooks(argv) = [argv.first, *Git::Checkouts::NO_HOOKS, *argv.drop(1)]
    end

    # Use the repository's retrying transport, but never check out a local branch or run its hooks.
    class StackRebaseGit
      REBASE_FLAGS = %w[-c rebase.updateRefs=false -c rerere.enabled=false].freeze

      def initialize(repo, git: Git.new(command: StackGitCommand.new))
        @repo, @git = repo, git
      end

      def fetch(branch, target:)
        refs = [target, branch].map { |name| refspec(name) }
        git.call(repo, "fetch", "--no-tags", "--no-write-fetch-head", "--no-recurse-submodules", "--refmap=", "origin", *refs)
        StackRange.new(remote(target), remote(branch))
      end

      def ancestor?(base, of:)
        git.call(repo, "merge-base", base, of) == base
      end

      def replay(source, onto:)
        validate!(source)
        git.at_commit(repo, sha: source.head) do |tree|
          rebase(tree, base: source.base, onto: onto)
          verified_head(tree, source: source, onto: onto)
        end
      end

      def push(branch, head:, expected:)
        ref = "refs/heads/#{branch}"
        git.call(repo, "push", "--no-follow-tags", "--recurse-submodules=no", "--force-with-lease=#{ref}:#{expected}", "origin", "#{head}:#{ref}")
      end

      private

      attr_reader :git, :repo

      def refspec(name)
        raise Error, "invalid stack branch" unless BranchName.valid_name?(name)
        "+refs/heads/#{name}:refs/remotes/origin/#{name}"
      end

      def remote(name) = git.resolve_commit(repo, ref: "refs/remotes/origin/#{name}")

      def validate!(source)
        raise Error, "child does not descend from its recorded base" unless ancestor?(source.base, of: source.head)
        merges = git.call(repo, "rev-list", "--merges", "--max-count=1", "#{source.base}..#{source.head}")
        raise Error, "child contains merge commits requiring manual rebase" unless merges.empty?
      end

      # Pin both endpoints. HEAD is detached at the fetched child tip, even if the run still has its branch checked out.
      def rebase(tree, base:, onto:)
        git.call(tree, *REBASE_FLAGS, "rebase", "--merge", "--reapply-cherry-picks", "--empty=keep", "--no-gpg-sign", "--onto", onto, base)
      rescue Error
        raise unless abort_rebase(tree)
        raise RebaseConflict, "rebase conflicts with the new base"
      end

      def abort_rebase(tree)
        conflicts = !git.call(tree, "ls-files", "--unmerged").empty?
        git.call(tree, *REBASE_FLAGS, "rebase", "--abort")
        conflicts
      rescue Error
        # A failure before rebase starts has nothing to abort. Git#at_commit always removes the worktree.
        nil
      end

      def verified_head(tree, source:, onto:)
        git.clean!(tree)
        head = git.head(tree)
        raise Error, "rebase did not preserve the child commits" unless head != onto && ancestor?(onto, of: head) && count(source) == count(StackRange.new(onto, head))
        head
      end

      def count(range) = git.call(repo, "rev-list", "--count", "#{range.base}..#{range.head}")
    end
  end
end
