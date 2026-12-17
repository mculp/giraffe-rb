# frozen_string_literal: true

require "digest"
require "json"

module Giraffe
  module Steps
    class Verify
      # Check results that passed, kept in run runtime by candidate and check settings,
      # so a resume after a pause for a person does not run the same checks again.
      class ChecksCache
        SECTION = "verify_checks_cache"
        SETTINGS = %w[checks lint verify_checks check_env sandbox_checks unsandboxed_checks check_timeout workflow_tools].freeze

        def initialize(run)
          @run = run
        end

        def digest
          Digest::SHA256.hexdigest(JSON.generate(SETTINGS.map { |key| run.config[key] }))
        end

        # The stored results for this candidate and these settings, or nil.
        def fetch(candidate)
          entry = run.state.fetch("runtime").fetch(SECTION, {})[candidate]
          return unless entry && entry["digest"] == digest
          results = entry["results"]
          results if results.is_a?(Array) && results.all? { |result| result["exit_code"].zero? }
        end

        # The stored results, or what the block runs now (kept when they all passed).
        def fetch_or_run(candidate)
          fetch(candidate) || yield.tap { |results| store(candidate, results: results) }
        end

        # Only runs where every check exited zero are kept, replacing any earlier candidate so state stays bounded.
        def store(candidate, results:)
          return unless results.all? { |result| result["exit_code"].zero? }
          run.checkpoint(SECTION, value: {candidate => {"digest" => digest, "results" => results}})
        end

        private

        attr_reader :run
      end
    end
  end
end
