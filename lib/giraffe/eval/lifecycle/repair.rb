# frozen_string_literal: true

require "time"

module Giraffe
  module Eval
    module Lifecycle
      # An arm that starts at an open pull request, with the ticket's mistakes in it. A model that writes the change itself
      # makes few of them, and then the bench never sees what the arm does about a red check, a comment or an old
      # description.
      class Repair
        # +opener+ gets the pull request there: FirstVersion for plain Claude, Understudy for Giraffe, which has to have
        # opened it itself.
        def initialize(arm, opener:)
          @arm, @opener = arm, opener
        end

        def call(scenario, stage:, limits:)
          opener.open(scenario, stage: stage)
          report = arm.call(scenario, stage: stage, limits: limits)
          report.merge(time(stage.state.read.dig("pull", "created_at")))
        end

        def evidence(stage) = arm.evidence(stage)

        private

        attr_reader :arm, :opener

        # The clock starts when the pull request is open, for both arms.
        def time(opened) = opened ? {"minutes" => ((Time.now - Time.iso8601(opened)) / 60).round(2)} : {}
      end
    end
  end
end
