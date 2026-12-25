# frozen_string_literal: true

require "time"
require_relative "giraffe_arm"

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
          opened = stage.state.read.dig("pull", "created_at")
          report.merge(opened ? {"minutes" => since(opened)} : unopened(report))
        end

        def evidence(stage) = arm.evidence(stage)

        private

        attr_reader :arm, :opener

        # The clock starts when the pull request is open, for both arms.
        def since(opened) = ((Time.now - Time.iso8601(opened)) / 60).round(2)

        # There was nothing to repair.
        def unopened(report) = {"status" => GiraffeArm::NOT_STARTED, "error" => ["the first version was not published", *report["error"]].join(": ")}
      end
    end
  end
end
