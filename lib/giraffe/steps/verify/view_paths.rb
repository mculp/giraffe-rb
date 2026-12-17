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

        def initialize(patterns: [], mode: "screen_checks")
          @diff = ScreenChecks::ViewDiff.new(patterns: patterns, mode: mode)
        end

        def any_changed?(git:, worktree:, from:, to:)
          diff.any_changed?(git: git, worktree: worktree, from: from, to: to)
        end

        def view_file?(path) = diff.view_file?(path)

        private

        attr_reader :diff
      end
    end
  end
end
