# frozen_string_literal: true

require_relative "stand_in"

module Giraffe
  module Eval
    module Lifecycle
      # Giraffe with a scripted model in place of Claude. It shows for free whether the harness, the simulated GitHub and this
      # machine can take every ticket to a ready pull request.
      class Rehearsal
        def initialize(arm)
          @arm = arm
        end

        def call(scenario, stage:, limits:)
          stage.command("claude", ruby: script(scenario, stage: stage))
          arm.call(scenario, stage: stage, limits: limits)
        end

        def evidence(stage) = arm.evidence(stage)

        private

        attr_reader :arm

        def script(scenario, stage:)
          <<~RUBY
            require "#{File.expand_path('stand_in', __dir__)}"
            include Giraffe::Eval::Lifecycle
            StandIn.new(Scenario.read("#{scenario.path('scenario.json')}"), state: Gh::State.new("#{stage.github}/state.json"), memory: "#{stage.root}/builds").call(ARGV)
          RUBY
        end
      end
    end
  end
end
