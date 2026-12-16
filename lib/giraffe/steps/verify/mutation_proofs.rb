# frozen_string_literal: true

require_relative "../../safe_path"

module Giraffe
  module Steps
    class Verify
      # Proves the mutations of a spec audit: each spec is run, at the line it cites, with its mutation applied. What a
      # spec cites is the model's to get right, so a spec the candidate did not change or a line it does not have is
      # refused as InvalidOutput, and the model is asked again.
      class MutationProofs
        def initialize(runner:, worktree:, paths:, spec_command:)
          @runner, @worktree, @paths, @spec_command = runner, worktree, paths, spec_command
        end

        # The runner's result for each spec, in order. A spec is checked just before its own mutation runs.
        def call(specs) = specs.map { |spec| prove(spec.fetch("ref"), patch: spec.fetch("patch")) }

        private

        attr_reader :runner, :worktree, :paths, :spec_command

        def prove(ref, patch:)
          require_changed_spec_line!(ref)
          runner.prove(patch, command: spec_command.for(ref)).merge("ref" => ref)
        rescue PatchRejected => error
          hint = error.message.include?("corrupt patch") ? "Check the hunk counts and trailing newline." : "Check the paths and context against the candidate."
          raise PatchRejected, "The mutation patch for #{ref} does not apply. #{hint}"
        end

        def require_changed_spec_line!(ref)
          path, line = ref.split(":", 2)
          return if paths.include?(path) && line.to_s.match?(/\A[1-9][0-9]*\z/) && line.to_i <= File.readlines(SafePath.new(worktree).file(path)).length
          raise InvalidOutput, "spec audit must cite a real changed spec and line: #{ref}"
        end
      end
    end
  end
end
