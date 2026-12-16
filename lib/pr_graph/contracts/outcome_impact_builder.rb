# frozen_string_literal: true

module PrGraph
  module Contracts
    class OutcomeImpactBuilder
      def initialize(attempt, clauses:, prior:, checks:)
        @attempt = attempt
        @clauses = clauses
        @prior = prior
        @checks = checks
      end

      def build(version:)
        validate_polarity!
        evidence = evidence_by_clause
        checks.fail!("#{attempt.node} must not introduce concrete outcome evidence") if forbidden_evidence?(evidence)
        {"outcome_coverage_version" => version, "node" => attempt.node, "attempt_id" => attempt.attempt_id,
         "clauses" => clauses.map { |id| impact_record(id, evidence: evidence[id]) }}
      end

      private

      attr_reader :attempt, :clauses, :prior, :checks

      def validate_polarity!
        return if %w[advanced contradicted].include?(attempt.polarity) || (attempt.node == "BUILD" && attempt.polarity == "unchanged")

        checks.fail!("invalid outcome impact polarity")
      end

      def forbidden_evidence?(evidence)
        %w[TRIAGE PLAN DONE].include?(attempt.node) && evidence.any?
      end

      def evidence_by_clause
        evidence = Hash.new { |hash, key| hash[key] = [] }
        attempt.outputs.each do |artifact|
          artifact.fetch("covered_outcomes").each { |id| evidence[id] << evidence_reference(artifact, outcome_id: id) }
        end
        evidence
      end

      def evidence_reference(artifact, outcome_id:)
        checks.fail!("#{attempt.node} evidence names undeclared outcome clause #{outcome_id}") unless clauses.include?(outcome_id)
        {"artifact_id" => artifact.fetch("artifact_id"), "perspective" => artifact.fetch("perspective")}
      end

      def impact_record(id, evidence:)
        refs = evidence.sort_by { |item| item.fetch("artifact_id") }
        {"outcome_id" => id, "status" => status(id, evidence: refs), "evidence" => refs}
      end

      def status(id, evidence:)
        return attempt.polarity if evidence.any?

        state = prior.dig("clauses", id, "state")
        state && state != "uncovered" ? "unchanged" : "uncovered"
      end
    end
  end
end
