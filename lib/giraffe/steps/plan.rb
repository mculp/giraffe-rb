# frozen_string_literal: true

require_relative "../requirements"
require_relative "../workflows/adopt_pr"
require_relative "../workflows/conditions"
require_relative "../workflows/step_tools"

module Giraffe
  module Steps
    # Plans the change from everything learned so far, and keeps the plan only once the coordinator's contracts accept it.
    class Plan
      def call(context)
        @context = context
        @tool_outputs, @tool_rows = Workflows::StepTools.new(context: context, node: "PLAN").run
        context.ask("plan", inputs: inputs) { |output| save(output) }
        context.finish
      end

      private

      attr_reader :context, :tool_outputs, :tool_rows, :requirements

      def inputs
        base = {"triage" => context.artifact("triage_brief"), "investigation" => optional_artifact("investigation_report"),
                "reproduction" => optional_artifact("repro_report"), "screen_checks" => context.run.config["screen_checks"].to_a,
                "diff" => Workflows::AdoptPr.diff(context), "review_app" => (true if review_app?)}.compact
        base.merge(custom_inputs)
      end

      def review_app? = Workflows::Conditions.new(run: context.run, services: context.services).review_app_planned?

      def optional_artifact(family)
        context.artifact(family)
      rescue Error
        nil
      end

      def custom_inputs
        settings = context.run.workflow&.dig("settings", "PLAN").to_h
        extra = settings.slice("required_sections", "output_format").compact
        tool_outputs.to_h.empty? ? extra : extra.merge("tool_outputs" => tool_outputs)
      end

      def save(output)
        validate_plan!(output)
        check_required_sections!(output)
        context.put("implementation_plan", content: output.fetch("implementation_plan"))
        context.put("test_plan", content: output.fetch("test_plan"))
        context.checkpoint("ui", value: output.fetch("ui"))
      end

      PLAN_CONTRACT = "The plan meets the engine's plan contract"

      # Missing or invalid output blocks: the unmet requirement is kept for the attempt before the error is raised.
      def validate_plan!(output)
        complete!(output)
        context.run.coordinator.validate_plan!(output["implementation_plan"], test_plan: output["test_plan"])
        @requirements = Array(tool_rows) + [Requirements.row(PLAN_CONTRACT, met: true, reason: "The coordinator accepted the plan and test plan")]
      rescue PrGraph::ContentError => error
        unmet!(error)
      end

      def complete!(output)
        missing = %w[implementation_plan test_plan].reject { |key| output[key] }
        raise PrGraph::InvalidContent, "The plan is incomplete: missing #{missing.join(', ')}." unless missing.empty?
        require_scenarios!(output)
      end

      # A review app nobody told what to look at proves only that the candidate deploys.
      def require_scenarios!(output)
        return unless output["ui"] && review_app? && Array(output.dig("test_plan", "scenarios")).empty?
        raise PrGraph::InvalidContent, "The plan is incomplete: it changes what people see and this repository has a review app, so test_plan needs at least one browser scenario."
      end

      def unmet!(error)
        context.record_requirements([Requirements.row(PLAN_CONTRACT, met: false, reason: error.message)])
        raise error
      end

      # The declared required_sections rule from the pinned workflow layers on top of the engine's own check; it can
      # only add requirements. Each result is kept as a structured pass/unmet list, and an unmet one blocks the plan.
      def check_required_sections!(output)
        required = Array(context.run.workflow&.dig("settings", "PLAN", "required_sections"))
        return context.record_requirements(requirements) if required.empty?
        parts = [output["implementation_plan"], output["test_plan"]]
        results = required.map { |name| {"section" => name, "status" => section?(name, *parts) ? "pass" : "unmet"} }
        report_sections(results)
      end

      def report_sections(results)
        unmet = results.select { |row| row["status"] == "unmet" }.map { |row| row["section"] }
        context.checkpoint("plan_required_sections", value: {"rule" => "required_sections", "results" => results, "complete" => unmet.empty?})
        context.record_requirements(requirements + results.map { |row| section_requirement(row) })
        return if unmet.empty?
        raise PrGraph::InvalidContent, "The plan is incomplete: it lacks the required section#{'s' if unmet.size > 1} #{unmet.join(', ')}."
      end

      def section_requirement(row)
        met = row["status"] == "pass"
        Requirements.row("Plan includes the section #{row['section']}", met: met, reason: met ? "Found as a heading or field in the plan" : "Not found as a heading or field in the plan")
      end

      # A section is present when the plan has a field named for it, or a heading or label line for it ("## Rollback",
      # "Rollback:"). The name merely appearing inside a sentence does not count.
      def section?(name, *parts)
        wanted = normalize(name)
        !wanted.empty? && headings(*parts).any? { |heading| normalize(heading) == wanted }
      end

      def normalize(text)
        cleaned = text.to_s.unicode_normalize.strip.gsub(/\A(?:#+\s+|\*\*)|(?:\*\*|:)+\z/, "").strip
        words = cleaned.downcase.gsub(/[^\p{L}\p{M}\p{N}]+/, " ").strip
        words.empty? ? cleaned : words
      end

      def headings(*parts) = parts.flat_map { |part| part_headings(part) }

      def part_headings(part)
        case part
        when Hash then part.keys.map(&:to_s) + headings(*part.values)
        when Array then headings(*part)
        else part.to_s.lines.select { |line| heading_line?(line) }
        end
      end

      def heading_line?(line) = line.match?(/\A\s*#+\s+\S/) || line.match?(/\A\s*(?:\*\*)?[^:\n]{1,80}:\s*(?:\*\*)?\s*\z/) || line.match?(/\A\s*\*\*[^*\n]{1,80}\*\*\s*\z/)
    end
  end
end
