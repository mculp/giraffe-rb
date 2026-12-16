# frozen_string_literal: true

require_relative "batch"
require_relative "still_red"

module Giraffe
  module Steps
    class Build
      # Start with the plan's units. Once a later gate sends the candidate back, work on its finding.
      class Batches
        def initialize(context) = @context = context

        def call(plan)
          publication = publication_feedback
          return fix_publication(plan, feedback: publication) if publication
          verification = context.runtime["verification_feedback"]
          return fix_verification(plan, feedback: verification) if verification
          plan.fetch("steps").each { |unit| Batch.new(context, unit: unit.fetch("id"), assignment: {"assignment" => unit}).call }
        end

        private

        attr_reader :context

        def publication_feedback
          feedback = context.runtime["post_publication_feedback"]
          return unless feedback
          edge = context.run.events.reverse.find { |event| event["e"] == "edge" && event["to"] == "BUILD" && event["finding_id"] }
          feedback if edge&.dig("from") == feedback["node"]
        end

        def fix_publication(plan, feedback:)
          inputs = {"plan" => plan, "post_publication_feedback" => feedback, "assignment" => {"intent" => "Address post-publication findings"}}
          Batch.new(context, unit: "post-publication-fix", assignment: inputs).call
        end

        def fix_verification(plan, feedback:)
          Batch.new(context, unit: "verification-fix", assignment: {"plan" => plan, "verification_feedback" => feedback}).call
          StillRed.new(context, feedback: feedback).call
        end
      end
    end
  end
end
