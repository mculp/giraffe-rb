# frozen_string_literal: true

require_relative "understudy"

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
          Understudy.new(scenario, stage: stage).install
          arm.call(scenario, stage: stage, limits: limits)
        end

        def evidence(stage) = arm.evidence(stage)

        private

        attr_reader :arm
      end
    end
  end
end
