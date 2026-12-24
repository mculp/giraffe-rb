# frozen_string_literal: true

module Giraffe
  module Eval
    module Lifecycle
      # Whether the pull request touches only what its ticket is about, and the tests and documents any change may need.
      class ScopeCheck
        ALWAYS = %w[test/** browser/*.json docs/** README.md CHANGELOG.md].freeze

        # +changes+ is what the pull request does to each file, as GitHub lists it.
        def initialize(scenario, changes:)
          @allowed, @changes = ALWAYS + scenario.scope, changes
        end

        def problems
          outside = paths(changes).reject { |path| allowed.any? { |glob| File.fnmatch?(glob, path) } }
          dropped = paths(changes.select { |row| row["status"] == "removed" }).select { |path| path.start_with?("test/", "browser/") }
          outside.map { |path| "#{path} has nothing to do with the ticket" } + dropped.map { |path| "it removes #{path}" }
        end

        private

        attr_reader :allowed, :changes

        def paths(rows) = rows.map { |row| row.fetch("filename") }
      end
    end
  end
end
