# frozen_string_literal: true

require_relative "../../screen_checks/view_diff"

module Giraffe
  module Steps
    class Verify
      # Delegates view-diff classification to Giraffe::ScreenChecks::ViewDiff so core VERIFY and external
      # ScreenChecks callers share one single source of truth.
      class ViewPaths
        VIEW_EXT = ScreenChecks::ViewDiff::VIEW_EXT
        VIEW_DIR = ScreenChecks::ViewDiff::VIEW_DIR

        # Git names files from its root, but a package's configuration may name them from the package.
        def self.configured(config, mode:)
          patterns, subdir = Array(config["screen_check_paths"]), config["repo_subdir"]
          nested = subdir ? patterns.map { |pattern| File.join(subdir, pattern.strip.delete_prefix("./")) } : []
          new(patterns: patterns + nested, mode: mode)
        end

        def initialize(patterns: [], mode: "screen_checks")
          @diff = ScreenChecks::ViewDiff.new(patterns: patterns, mode: mode)
        end

        def any_changed?(git:, worktree:, from:, to:)
          diff.any_changed?(git: git, worktree: worktree, from: from, to: to)
        end

        def backend_only?(git:, worktree:, from:, to:)
          diff.backend_only?(git: git, worktree: worktree, from: from, to: to)
        end

        def view_file?(path) = diff.view_file?(path)

        private

        attr_reader :diff
      end
    end
  end
end
