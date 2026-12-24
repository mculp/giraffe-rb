# frozen_string_literal: true

require "fileutils"
require_relative "stand_in"

module Giraffe
  module Eval
    module Lifecycle
      # Puts the scripted model where Giraffe looks for the trial's claude command.
      class Understudy
        # Until the pull request is open. From then on the machine's own Claude answers, and Giraffe checks the version of
        # that one.
        def self.open(scenario, stage:)
          own = File.join(stage.tools, "claude")
          FileUtils.mv(File.join(stage.bin, "claude"), own)
          new(scenario, stage: stage).install("exec(\"#{own}\", *ARGV) if ARGV.include?(\"--version\") || state.read[\"pull\"]\n")
        end

        def initialize(scenario, stage:)
          @scenario, @stage = scenario, stage
        end

        # +first+ is Ruby that runs before the scripted model answers.
        def install(first = "")
          stage.command("claude", ruby: <<~RUBY)
            require "#{File.expand_path('stand_in', __dir__)}"
            include Giraffe::Eval::Lifecycle
            state = Gh::State.new("#{stage.github}/state.json")
            #{first}StandIn.new(Scenario.read("#{scenario.path('scenario.json')}"), state: state, memory: "#{stage.root}/builds").call(ARGV)
          RUBY
        end

        private

        attr_reader :scenario, :stage
      end
    end
  end
end
