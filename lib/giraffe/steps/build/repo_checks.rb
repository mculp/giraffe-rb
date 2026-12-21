# frozen_string_literal: true

module Giraffe
  module Steps
    class Build
      # Surfaces configured repository verification commands to BUILD batches and review check runs.
      module RepoChecks
        KEYS = %w[checks spec_command changed_test_command lint build_commands].freeze

        def self.commands(config) = config["checks"].to_a + config["build_commands"].to_a

        def self.payload(config)
          KEYS.each_with_object({}) do |key, out|
            list = config[key].to_a
            out[key] = list unless list.empty?
          end
        end
      end
    end
  end
end
