# frozen_string_literal: true

require "digest"

module Giraffe
  class Git
    # What a writer's call may not change in git, taken before and after the call: the checkout's identity, the refs it
    # could make or move, and git's configuration and hooks. Only the engine commits, and nothing is pushed until it
    # publishes, so any difference means the call reached git itself.
    class WriterState
      def initialize(git:, identity:)
        @git, @identity = git, identity
      end

      def call(repo)
        branch = identity.fetch("branch")
        identity.merge("refs" => refs(repo, branch: branch), "config" => config(repo, branch: branch), "hooks" => digest(hook_files(repo)))
      end

      private

      attr_reader :git, :identity

      # Only this run's refs: its own branch, that branch's remote-tracking refs, tags and the stash. Other branches
      # belong to sibling worktrees. A push of this branch moves its remote-tracking ref, and a new tag appears here.
      def refs(repo, branch:)
        git.call(repo, "for-each-ref", "--format=%(refname) %(objectname)").lines.map(&:strip).select do |line|
          own_ref?(line.split(" ", 2).first, branch: branch)
        end
      end

      def own_ref?(ref, branch:)
        ref == "refs/heads/#{branch}" || ref == "refs/stash" || ref.start_with?("refs/tags/", "refs/replace/") ||
          (ref.start_with?("refs/remotes/") && ref.end_with?("/#{branch}"))
      end

      # The worktree's own config by file, the shared one by entry so that other branches' tracking settings are ignored.
      def config(repo, branch:)
        [digest([git_path(repo, name: "config.worktree")]), ConfigEntries.new(branch: branch).digest(git_path(repo, name: "config"))]
      end

      # The hooks git would run, wherever core.hooksPath points, and the common directory's own. Hooks kept in the
      # worktree are its files, which BUILD's protected-path guard names.
      def hook_files(repo)
        roots = [File.expand_path(repo), File.realpath(repo)].map { |root| "#{root}/" }
        dirs = [git_path(repo, name: "hooks"), File.join(git.common(repo), "hooks")].uniq.reject { |dir| roots.any? { |root| "#{File.expand_path(dir)}/".start_with?(root) } }
        dirs.flat_map { |dir| Dir.glob(File.join(dir, "**", "*"), File::FNM_DOTMATCH) }.sort
      end

      def git_path(repo, name:) = File.expand_path(git.call(repo, "rev-parse", "--git-path", name), repo)

      # A hook made executable is as much a change as a hook rewritten.
      def digest(paths) = Digest::SHA256.hexdigest(paths.map { |path| [path, *file_state(path)] }.inspect)

      def file_state(path)
        stat = File.lstat(path)
        [stat.mode, (Digest::SHA256.file(path).hexdigest if stat.file?)]
      rescue Errno::ENOENT
        nil
      end
    end
  end
end
