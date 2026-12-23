# frozen_string_literal: true

require_relative "../investigation_scope"
require_relative "../scope_guidance"
require_relative "../workflows/adopt_pr"

module Giraffe
  module Steps
    # Reads the ticket three ways, each a call of its own that starts from the same triage brief: the ticket itself,
    # prior art for it, and the codebase it will land in.
    class Investigate
      PERSPECTIVES = %w[ticket prior_art codebase].freeze

      def call(context)
        @context = context
        @diff = Workflows::AdoptPr.diff(context)
        reports = PERSPECTIVES.to_h { |perspective| [perspective, investigate(perspective)] }
        context.put("investigation_report", content: report(reports))
        context.finish
      end

      private

      attr_reader :context, :diff

      def report(reports)
        rulings = InvestigationScope.effective(context.run, attempt_id: context.attempt)
        result = {"reports" => reports}
        rulings.empty? ? result : result.merge("scope_rulings" => rulings)
      end

      def investigate(perspective)
        triage = context.artifact("triage_brief")
        inputs = {"perspective" => perspective, "triage" => triage}.merge(ScopeGuidance.new(triage.fetch("outcome_register")).inputs)
        inputs["diff"] = diff if diff
        context.ask("investigate", inputs: inputs, unit: perspective)
      end
    end
  end
end
