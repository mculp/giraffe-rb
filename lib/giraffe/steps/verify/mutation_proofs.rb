# frozen_string_literal: true

require_relative "../../ordered_pool"
require_relative "../../proof_concurrency"
require_relative "../../safe_path"

module Giraffe
  module Steps
    class Verify
      # Proves the mutations of a spec audit: each spec is run, at the line it cites, with its mutation applied. What a
      # spec cites is the model's to get right, so a spec the candidate did not change or a line it does not have is
      # refused as InvalidOutput, and the model is asked again.
      #
      # Each proof has a checkout of its own, so several run at once. The proofs come back in the specs' order, and a
      # failure is the one the earliest failing spec would have raised, whichever finishes first.
      class MutationProofs
        DETAIL_LIMIT = 300

        # `concurrency` is how many run at once, and 1 runs them in turn.
        def initialize(runner:, worktree:, paths:, **options)
          @runner, @worktree, @paths = runner, worktree, paths
          @spec_command = options.fetch(:spec_command)
          @concurrency = options.fetch(:concurrency, ProofConcurrency::MAX)
        end

        # The runner's result for each spec, in order. What costs nothing to refuse is refused before anything runs, and
        # no mutation runs until every spec is known to pass without one.
        def call(specs)
          specs.each { |spec| require_changed_spec_line!(spec.fetch("ref")) }
          specs.each { |spec| refuse_new_files!(spec) }
          at_once(specs.map { |spec| command_for(spec) }.uniq) { |command| runner.baseline(command) }
          at_once(specs) { |spec| prove(spec) }
        end

        private

        attr_reader :runner, :worktree, :paths, :spec_command, :concurrency

        def at_once(items, &) = OrderedPool.map(items, limit: concurrency, &)
        def command_for(spec) = spec_command.for(spec.fetch("ref"))
        def refuse_new_files!(spec) = naming(spec) { runner.refuse_new_files!(spec.fetch("patch")) }

        def prove(spec)
          naming(spec) { runner.prove(spec.fetch("patch"), command: command_for(spec)).merge(spec.slice("ref")) }
        end

        # A patch that does not apply is reported with the spec it was written for.
        def naming(spec)
          yield
        rescue PatchRejected => error
          raise PatchRejected, rejection(spec.fetch("ref"), message: error.message)
        end

        def rejection(ref, message:)
          hint = message.include?("corrupt patch") ? "Check the hunk counts and trailing newline." : "Check the paths and context against the candidate."
          detail = bounded_detail(message)
          detail.empty? ? "The mutation patch for #{ref} does not apply. #{hint}" : "The mutation patch for #{ref} does not apply: #{detail}. #{hint}"
        end

        # The git reason on one line, without the prefix Repository adds and without a trailing period doubling ours.
        def bounded_detail(message)
          text = message.sub(/\Apatch does not apply:\s*/, "").gsub(/\s+/, " ").strip.sub(/\.+\z/, "")
          text.length > DETAIL_LIMIT ? "#{text[0, DETAIL_LIMIT - 1]}…" : text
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
