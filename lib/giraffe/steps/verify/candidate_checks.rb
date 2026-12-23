# frozen_string_literal: true

require_relative "../../proof_concurrency"

module Giraffe
  module Steps
    class Verify
      # Runs everything the repository asks of a candidate and returns the results in the configured order. Lint commands
      # only read the checkout, so up to `concurrency` run at once. Checks may share fixtures or ports, so they run in turn.
      class CandidateChecks
        def initialize(context, concurrency: ProofConcurrency::MAX)
          @context, @concurrency = context, concurrency
        end

        def call = lint.length > 1 && concurrency > 1 ? with_parallel_lint : context.read_only_checks(checks + lint + verify_checks)

        private

        attr_reader :context, :concurrency

        def with_parallel_lint
          context.recorded_checks { run(checks) + run(lint, concurrency: concurrency) + run(verify_checks) }
        end

        def run(commands, **options)
          commands.empty? ? [] : context.checks.run(context.workdir, commands: commands, **options)
        end

        def checks = context.run.config["checks"]
        def lint = context.run.config["lint"]
        def verify_checks = context.run.config["verify_checks"].to_a
      end
    end
  end
end
