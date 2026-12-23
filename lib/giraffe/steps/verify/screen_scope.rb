# frozen_string_literal: true

require_relative "view_paths"

module Giraffe
  module Steps
    class Verify
      # Whether a candidate can have changed a screen. The repository's screen_check_paths say which files draw one.
      # Without them only a diff of backend Ruby, tests and docs counts as untouched; any other file might be seen.
      class ScreenScope
        BACKEND_ONLY = "only backend Ruby under lib/, tests or docs changed since the base, and no screen_check_paths are set"

        def initialize(context) = @context = context

        def untouched?(candidate)
          range = {git: context.git, worktree: context.worktree, from: context.base_sha, to: candidate}
          patterns.empty? ? paths.backend_only?(**range) : !paths.any_changed?(**range)
        end

        def provenance(candidate)
          compared = {"compared_from_sha" => context.base_sha, "compared_to_sha" => candidate}
          return {"skipped_reason" => BACKEND_ONLY}.merge(compared) if patterns.empty?
          {"skipped_reason" => "no file changed since the base matches screen_check_paths (#{patterns.join(', ')})",
           "screen_check_paths" => patterns}.merge(compared)
        end

        private

        attr_reader :context

        def patterns = Array(context.run.config["screen_check_paths"])
        def paths = ViewPaths.configured(context.run.config, mode: "human_look")
      end
    end
  end
end
