# frozen_string_literal: true

require "fileutils"
require_relative "../../errors"

module Giraffe
  module Steps
    class Build
      # Reverts only the paths recorded by an interrupted BUILD batch inside its worktree, never running reset --hard
      # or git clean across the whole tree.
      class Discard
        OFF_LIMITS = %w[. .. .git].freeze

        def initialize(git, worktree:)
          @git = git
          @worktree = worktree
          @root = File.realpath(worktree)
        end

        def call(entry)
          added = revert_modified(Array(entry["modified"]))
          (Array(entry["untracked"]) | added).each { |relative| remove_untracked(relative) }
        end

        private

        attr_reader :git, :worktree, :root

        def revert_modified(paths)
          return [] if paths.empty?
          paths.each { |relative| worktree_path(relative) }
          git.call(worktree, "-c", "core.hooksPath=/dev/null", "reset", "-q", "HEAD", "--", *paths)
          checkout_in_head(paths)
        end

        def checkout_in_head(paths)
          in_head = paths & head_paths
          git.call(worktree, "-c", "core.hooksPath=/dev/null", "checkout", "--", *in_head) if in_head.any?
          paths - in_head
        end

        def head_paths = git.call(worktree, "ls-tree", "-r", "--name-only", "-z", "HEAD").split("\0")

        def remove_untracked(relative)
          path = worktree_path(relative)
          FileUtils.rm_f(path)
          prune_empty_dirs(File.dirname(path))
        end

        def worktree_path(relative)
          path = File.expand_path(relative, root)
          raise Error, "interrupted path escapes worktree: #{relative}" unless safe_path?(relative, path: path)
          path
        end

        def safe_path?(relative, path:)
          return false if relative.empty? || relative.start_with?("/", "~") || relative.include?("\0")
          return false if relative.split("/").map(&:downcase).intersect?(OFF_LIMITS)
          path.start_with?("#{root}/") && inside_root?(real_parent(path))
        end

        def inside_root?(dir) = dir == root || dir.start_with?("#{root}/")

        def real_parent(path)
          dir = File.dirname(path)
          dir = File.dirname(dir) until File.exist?(dir)
          File.realpath(dir)
        end

        def prune_empty_dirs(dir)
          while dir != root && dir.start_with?("#{root}/") && Dir.exist?(dir) && Dir.empty?(dir)
            Dir.rmdir(dir)
            dir = File.dirname(dir)
          end
        end
      end
    end
  end
end
