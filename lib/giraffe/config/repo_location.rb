# frozen_string_literal: true

require "open3"
require_relative "../errors"

module Giraffe
  class Config
    # Resolves a configured repository or monorepo package directory into its enclosing git toplevel
    # (`git_root`) and relative package subdirectory (`repo_subdir`, or nil when at the git root).
    class RepoLocation
      Result = Data.define(:repo, :git_root, :repo_subdir) do
        def monorepo? = !repo_subdir.nil?
        def workdir(worktree) = RepoLocation.workdir_for(worktree, subdir: repo_subdir)
      end

      def self.resolve(repo) = new(repo).resolve
      def self.git_root(config)
        root = config.fetch("git_root", nil)
        root.nil? ? resolve(config.fetch("repo")).git_root : root
      end
      def self.workdir(config, worktree:) = workdir_for(worktree, subdir: config["repo_subdir"])

      def self.workdir_for(worktree, subdir:)
        subdir && !subdir.empty? ? File.join(worktree, subdir) : worktree
      end

      def self.strip_subdir(path, subdir:)
        return path if subdir.nil? || subdir.empty?
        prefix = "#{subdir}/"
        path.start_with?(prefix) ? path.delete_prefix(prefix) : path
      end

      def self.git_root_for(cwd, subdir:)
        subdir.nil? || subdir.empty? ? cwd : resolve(cwd).git_root
      end

      def self.validate!(data)
        root, subdir = data["git_root"], data["repo_subdir"]
        raise Error, "git_root must be a non-empty string" unless root.nil? || (root.is_a?(String) && !root.empty?)
        raise Error, "repo_subdir must be a relative path" unless subdir.nil? || valid_subdir?(subdir)
        raise Error, "worktree_hydrate must be auto or off" unless %w[auto off].include?(data.fetch("worktree_hydrate", "auto"))
      end

      def self.valid_subdir?(subdir)
        subdir.is_a?(String) && !subdir.empty? && !subdir.start_with?("/") && !subdir.split("/").include?("..")
      end
      private_class_method :valid_subdir?

      def initialize(repo)
        @repo = File.expand_path(repo)
      end

      def resolve
        top = git_toplevel
        return standalone unless top
        build_result(top)
      end

      private

      attr_reader :repo

      def standalone = Result.new(repo: repo, git_root: repo, repo_subdir: nil)

      def build_result(top)
        real_repo, real_top = File.realpath(repo), File.realpath(top)
        return standalone if real_repo == real_top
        subdir = relative_subdir(real_repo, root: real_top)
        Result.new(repo: repo, git_root: real_top, repo_subdir: subdir)
      end

      def relative_subdir(real_repo, root:)
        prefix = "#{root}/"
        real_repo.start_with?(prefix) ? real_repo.delete_prefix(prefix) : nil
      end

      def git_toplevel
        return unless File.directory?(repo)
        out, _err, status = Open3.capture3("git", "-C", repo, "rev-parse", "--show-toplevel")
        status.success? && !out.strip.empty? ? out.strip : nil
      rescue SystemCallError
        nil
      end
    end
  end
end
