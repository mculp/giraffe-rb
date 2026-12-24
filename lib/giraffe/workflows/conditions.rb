# frozen_string_literal: true

require_relative "../errors"
require_relative "../step_context"
require_relative "contract"

module Giraffe
  module Workflows
    # Whether a conditional gate of the graph (conditional_gates in the execution contract) applies to this run. A gate
    # whose prerequisite is unmet is never started in the coordinator. It is recorded as skipped, with the rule and the
    # reason, in the run's skipped_steps, which the schedule steps over and the views and the done manifest show.
    class Conditions
      def initialize(run:, services:)
        @run, @services = run, services
      end

      # Run-state prerequisites of the conditional gates. They are unchanged by template skips.
      CONDITIONAL = {"VALIDATE" => :no_proof_reason, "REVIEW-APP" => :no_review_app_reason}.freeze

      # nil when the node is not skipped, else {"rule" =>, "reason" =>}. A skip the workflow declares for an optional
      # node comes first and is never chosen at run time; otherwise a conditional gate's own prerequisite decides.
      def skip_reason(node, context: StepContext.new(run: run, services: services, node: node, attempt: nil))
        declared = declared_skip(node)
        return declared if declared
        check = CONDITIONAL[node]
        check && send(check, context)
      end

      # The argument array VALIDATE runs: the run's proof_command, or the workflow check that the triage brief or the
      # implementation plan names as the proof.
      def proof_command(context)
        return run.config["proof_command"] if run.config["proof_command"]
        name = %w[implementation_plan triage_brief].filter_map { |family| named_proof(context, family: family) }.first
        name && workflow_checks[name]
      end

      def ui?(context)
        ui = context.runtime["ui"]
        ui = context.artifact("triage_brief")["ui"] if ui.nil?
        ui ? true : false
      end

      # Whether a ticket that changes what people see would reach REVIEW-APP, so PLAN has to say what to look at there.
      def review_app_planned?
        Array(run.workflow&.dig("steps")).include?("REVIEW-APP") && !declared_skip("REVIEW-APP") && review_app_configured?
      end

      private

      attr_reader :run, :services

      def review_app_configured? = !run.config["review_app_command"].nil? || !services.review_app.nil?

      def workflow_checks = run.config["workflow_checks"].is_a?(Hash) ? run.config["workflow_checks"] : {}

      # Only an optional node with a stated reason in the pinned plan is skipped; anything else is ignored.
      def declared_skip(node)
        entry = Array(run.workflow&.dig("skips")).find { |skip| skip.is_a?(Hash) && skip["node"] == node }
        return unless entry && Contract::OPTIONAL_STAGES.include?(node)
        reason = entry["reason"]
        return unless reason.is_a?(String) && !reason.strip.empty?
        {"rule" => "template_skip", "reason" => reason}
      end

      def named_proof(context, family:)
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
        return if review_app_configured?
        {"rule" => "ui_yes", "reason" => "review-app not configured"}
      end
    end
  end
end
