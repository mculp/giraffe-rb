# frozen_string_literal: true

require_relative "view_paths"

module Giraffe
  module Steps
    class Verify
      # Whether a candidate touches any file the repository's screen_check_paths names. Without configured paths
      # nothing says which files a person can see, so no candidate counts as untouched.
      class ScreenScope
        def initialize(context) = @context = context

        def untouched?(candidate)
          return false if patterns.empty?
          paths = ViewPaths.configured(context.run.config, mode: "human_look")
          !paths.any_changed?(git: context.git, worktree: context.worktree, from: context.base_sha, to: candidate)
        end

        def provenance(candidate)
          {"skipped_reason" => "no file changed since the base matches screen_check_paths (#{patterns.join(', ')})",
           "screen_check_paths" => patterns, "compared_from_sha" => context.base_sha, "compared_to_sha" => candidate}
        end

        private

        attr_reader :context

        def patterns = Array(context.run.config["screen_check_paths"])
      end
    end
  end
end
