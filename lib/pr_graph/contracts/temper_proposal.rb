# frozen_string_literal: true

module PrGraph
  module Contracts
    class TemperProposal
      def initialize(read, origin:, reporter: TemperReport.new)
        @read = read
        @origin = origin
        @reporter = reporter
      end

      def propose(draft)
        return {"skipped" => read["skipped"]} if read.key?("skipped")

        plan_candidates(candidates_from(draft))
      end

      private

      attr_reader :read, :origin, :reporter

      def plan_candidates(candidates)
        accepted, refused = candidates.partition { |candidate| candidate.refusal.nil? }
        plan = build_plan(accepted.map { |candidate| operation(candidate) })
        refusals = refused.map { |candidate| candidate.refusal_record(candidate.refusal) }
        {"plan" => plan, "tags" => tags, "refused" => refusals, "summary" => reporter.render(plan, refused: refusals)}
      end

      def candidates_from(draft)
        unless draft.is_a?(Hash) && draft["candidates"].is_a?(Array)
          raise TemperGrounding::DraftError, "candidates must be a JSON object with a candidates array"
        end

        draft["candidates"].map.with_index { |candidate, index| build_candidate(candidate, index: index) }
      end

      def build_candidate(candidate, index:)
        return InvalidCandidate.new(index: index) unless candidate.is_a?(Hash)

        TemperCandidate.new(candidate, index: index, rule: TemperKind.for(candidate["kind"]))
      end

      def operation(candidate)
        existing = read.fetch("origins", {})[candidate.origin_uri(origin.pr)]
        candidate.operation(origin.pr, existing: existing)
      end

      def build_plan(resources)
        edges = resources.filter_map { |op| edge(op, anchor: read["anchor"]) }
        {"plan_version" => 1, "produced_by" => "extract-candidates", "roadmap_context" => read.fetch("context"),
         "resources" => resources, "edges" => edges}
      end

      def edge(op, anchor:)
        return unless anchor && op["verdict"] == "new"

        {"from" => op["local_id"], "to" => anchor.fetch("id"), "kind" => "near", "label" => "about"}
      end

      def tags
        slug = read.fetch("context").split("/").last
        ["roadmap-project", "project-#{slug}", "team-#{origin.team}", "linear-#{origin.issue.downcase}"]
      end
    end
  end
end
