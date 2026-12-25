# frozen_string_literal: true

require "stringio"
require "tempfile"
require_relative "stand_in"

module Giraffe
  module Eval
    module Lifecycle
      # Answers for Claude only where the first version of the change is written and let through. The rest is Claude's own.
      # That includes the plan, because the browser scenarios it asks for are run on the open pull request.
      class Handover
        SCRIPTED = %w[build review audit pr_body].freeze

        # +own+ is the claude command that the trial had before.
        def initialize(scenario, state:, own:)
          @stand_in, @state, @own = StandIn.new(scenario, state: state), state, own
        end

        def call(argv, input: $stdin)
          exec(own, *argv) if argv.include?("--version")
          prompt = input.read
          scripted?(prompt) ? stand_in.call(argv, input: StringIO.new(prompt)) : hand_over(argv, prompt: prompt)
        end

        private

        attr_reader :stand_in, :state, :own

        def scripted?(prompt) = SCRIPTED.include?(StandIn.role(prompt)) && state.read["pull"].nil?

        # Claude reads the prompt from the start, from a file that is gone when it ends.
        def hand_over(argv, prompt:)
          file = Tempfile.create.tap { |open| File.unlink(open.path) }
          file.write(prompt)
          file.rewind
          exec(own, *argv, in: file)
        end
      end
    end
  end
end
