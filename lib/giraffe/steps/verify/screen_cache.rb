# frozen_string_literal: true

require "digest"
require "json"
require_relative "view_paths"

module Giraffe
  module Steps
    class Verify
      # Remembers passing screen-check evidence for an earlier candidate SHA in the same run so VERIFY can carry it
      # forward when subsequent commits change no view or UI files.
      class ScreenCache
        SECTION = "verify_screen_cache"
        SETTINGS = %w[screen_checks screen_check_paths].freeze

        def initialize(run) = @run = run

        def digest = Digest::SHA256.hexdigest(JSON.generate(SETTINGS.map { |key| run.config[key] }))

        def fetch(candidate, git:, worktree:)
          entry = valid_entry
          return unless entry && screenshots_present?(entry["screenshots"])
          return if view_paths(entry["mode"]).any_changed?(git: git, worktree: worktree, from: entry["candidate_sha"], to: candidate)
          entry
        end

        def store(candidate, mode:, checks: [], screenshots: [])
          value = {"candidate_sha" => candidate, "digest" => digest, "mode" => mode, "checks" => checks, "screenshots" => screenshots}
          run.checkpoint(SECTION, value: value)
        end

        def provenance(prior_sha)
          {"reused_from_sha" => prior_sha, "skipped_reason" => "no view changes since #{prior_sha[0, 7]}"}
        end

        private

        attr_reader :run

        def valid_entry
          entry = run.state.fetch("runtime", {}).fetch(SECTION, nil)
          entry if entry.is_a?(Hash) && entry["digest"] == digest && entry["candidate_sha"]
        end

        def screenshots_present?(shots)
          Array(shots).all? { |shot| shot.is_a?(Hash) && File.file?(shot["path"].to_s) }
        end

        def view_paths(mode) = ViewPaths.new(patterns: run.config["screen_check_paths"], mode: mode)
      end
    end
  end
end
