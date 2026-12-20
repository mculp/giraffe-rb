# frozen_string_literal: true

require_relative "../../config/repo_location"

module Giraffe
  module Steps
    class Verify
      # The command that runs one spec, made from the repository's spec_command with {spec} and {line} filled in.
      class SpecCommand
        def initialize(arguments, subdir: nil) = (@arguments, @subdir = arguments, subdir)

        # A ref names a spec file and, after a colon, a line of it. Without a line the whole file runs.
        def for(ref)
          path, line = ref.split(":", 2)
          spec_path = Config::RepoLocation.strip_subdir(path, subdir: subdir)
          command = line ? arguments : whole_file_arguments
          command.map { |arg| arg.gsub("{spec}", spec_path).gsub("{line}", line.to_s) }
        end

        private

        attr_reader :arguments, :subdir

        # "path:" is not a location a framework can load, and an argument carrying only the line means nothing.
        def whole_file_arguments
          stripped = arguments.map { |arg| arg.gsub("{spec}:{line}", "{spec}") }
          stripped.reject { |arg| arg.include?("{line}") && !arg.include?("{spec}") }
        end
      end
    end
  end
end
