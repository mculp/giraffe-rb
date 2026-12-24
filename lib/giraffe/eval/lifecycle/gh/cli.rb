# frozen_string_literal: true

require_relative "errors"
require_relative "state"
require_relative "arguments"
require_relative "origin"
require_relative "output"
require_relative "pull"
require_relative "rest_view"
require_relative "graph_view"
require_relative "graph_ql"
require_relative "routes"
require_relative "api_command"
require_relative "json_view"
require_relative "text_view"
require_relative "pr_command"
require_relative "run_command"

module Giraffe
  module Eval
    module Lifecycle
      # The gh that a trial finds on its PATH. This directory needs only Ruby itself, because it is copied into the trial's
      # own directory: a sandboxed agent cannot read this checkout.
      module Gh
        # One gh command against the simulated pull request.
        class Cli
          COMMANDS = {"api" => ApiCommand, "pr" => PrCommand, "run" => RunCommand}.freeze
          KEPT = 300

          def self.call(argv, path:) = new(State.new(path)).call(argv)

          def initialize(state, out: $stdout, err: $stderr, sleeper: Kernel.method(:sleep))
            @state, @out, @err, @sleeper = state, out, err, sleeper
          end

          def call(argv)
            respond(argv)
          rescue Refused => e
            stop(e.message)
          rescue Unsupported => e
            stop("this GitHub does not support #{note('unsupported', entry: e.message)}")
          end

          private

          attr_reader :state, :out, :err, :sleeper

          def respond(argv)
            note("calls", entry: argv.map { |word| word[0, KEPT] })
            output = settled(argv)
            out.print(output.text)
            output.status
          end

          def note(list, entry:)
            state.update { |data| data[list] << entry }
            entry
          end

          def stop(message)
            err.puts("gh: #{message}")
            1
          end

          # The lock is let go between two looks, so that CI and the reviewer can report meanwhile.
          def settled(argv)
            loop do
              output = answer(argv)
              return output unless output.status == TextView::PENDING && (argv.include?("--watch") || argv[0, 2] == %w[run watch])
              sleeper.call(2)
            end
          end

          def answer(argv)
            return about(argv) unless COMMANDS.key?(argv.first)
            state.update { |data| COMMANDS.fetch(argv.first).new(data, origin: Origin.new(data["origin"])).call(argv.drop(1)) }
          end

          def about(argv)
            return Output.lines("gh version 2.83.1 (2026-10-14)") if [%w[--version], %w[version]].include?(argv)
            return Output.lines("github.com", "  Logged in to github.com account #{AUTHOR['login']}") if argv.first(2) == %w[auth status]
            raise Unsupported, argv.first(2).join(" ") unless argv.first(2) == %w[repo view]
            Output.json({"nameWithOwner" => state.read["repo"], "name" => state.read["repo"].split("/").last, "owner" => {"login" => state.read["repo"].split("/").first}, "defaultBranchRef" => {"name" => "main"}})
          end
        end
      end
    end
  end
end
