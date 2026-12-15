# frozen_string_literal: true

require_relative "../errors"
require_relative "../step_context"

module Giraffe
  module Workflows
    # Whether a conditional gate of the graph (conditional_gates in the execution contract) applies to this run. A gate
    # whose prerequisite is unmet is never started in the coordinator. It is recorded as skipped, with the rule and the
    # reason, in the run's skipped_steps, which the schedule steps over and the views and the done manifest show.
    class Conditions
      def initialize(run, services)
        @run, @services = run, services
      end

      # nil when the node is not conditional or its prerequisite is met, else {"rule" =>, "reason" =>}.
      def skip_reason(node, context = StepContext.new(@run, @services, node, nil))
        case node
        when "VALIDATE" then no_proof_reason(context)
        when "REVIEW-APP" then no_review_app_reason(context)
        end
      end

      # The argument array VALIDATE runs: the run's proof_command, or the workflow check that the triage brief or the
      # implementation plan names as the proof.
      def proof_command(context)
        return @run.config["proof_command"] if @run.config["proof_command"]
        name = %w[implementation_plan triage_brief].filter_map { |family| named_proof(context, family) }.first
        name && (@run.config["workflow_checks"] || {})[name]
      end

      def ui?(context)
        ui = context.runtime["ui"]
        ui = context.artifact("triage_brief")["ui"] if ui.nil?
        ui ? true : false
      end

      private

      def named_proof(context, family)
        context.artifact(family)["proof_check"]
      rescue Error
        nil
      end

      def no_proof_reason(context)
        return if proof_command(context)
        {"rule" => "validate_named", "reason" => "no proof command named"}
      end

      def no_review_app_reason(context)
        return {"rule" => "ui_yes", "reason" => "ui not required"} unless ui?(context)
        return if @run.config["review_app_command"] || @services.review_app
        {"rule" => "ui_yes", "reason" => "review-app not configured"}
      end
    end
  end
end
