# frozen_string_literal: true

require "json"
require_relative "field_assertions"
require_relative "outcome_impact_builder"
require_relative "outcome_impact_validation"
require_relative "outcome_evidence"
require_relative "outcome_disposition"
require_relative "outcome_projection"

module PrGraph
  class OutcomeCoverage
    class CoverageError < ContractError; end

    ImpactAttempt = Data.define(:node, :attempt_id, :outputs, :polarity)

    attr_reader :contract

    def initialize(contract_path: nil, checks: Contracts::FieldAssertions.new(error_class: CoverageError))
      @checks = checks
      @contract = load_contract(contract_path)
      validate_contract!
    end

    def version
      contract.fetch("outcome_coverage_version")
    end

    def build_impact!(attempt, clauses:, prior:)
      builder = build_impact_builder(attempt, clauses: clauses, prior: prior)
      impact = builder.build(version: version)
      validate_impact!(impact, clauses: clauses, artifacts: attempt.outputs)
      impact
    end

    def project!(run, clauses:, planned_uncovered: [], waived: {})
      build_projection(run, clauses: clauses).project!(waived: waived, planned_uncovered: planned_uncovered)
    end

    def finalize!(requested, clauses:, projection:, planned_uncovered:)
      build_disposition(clauses, projection: projection, planned_uncovered: planned_uncovered).finalize!(requested, contract: contract)
    end

    def validate_impact!(impact, clauses:, artifacts:)
      build_impact_validator(impact, clauses: clauses).validate!(artifacts)
    end

    private

    attr_reader :checks

    def load_contract(path)
      default_path = File.expand_path("../../../references/outcome-coverage-v1.json", __dir__)
      JSON.parse(File.read(path || default_path))
    rescue JSON::ParserError => e
      raise CoverageError, "invalid outcome coverage contract: #{e.message}"
    end

    def validate_contract!
      checks.fail!("outcome_coverage_version must be 1") unless contract["outcome_coverage_version"] == 1
      checks.fail!("impact statuses are invalid") unless contract["impact_statuses"] == %w[advanced contradicted unchanged uncovered]
      expected = %w[covered waived deliberately_excluded inexpressible explicitly_unexamined]
      checks.fail!("terminal statuses are invalid") unless contract["terminal_statuses"] == expected
    end

    def build_impact_builder(attempt, clauses:, prior:)
      Contracts::OutcomeImpactBuilder.new(attempt, clauses: clauses, prior: prior, checks: checks)
    end

    def build_impact_validator(impact, clauses:)
      Contracts::OutcomeImpactValidation.new(impact, clauses: clauses, contract: contract, checks: checks)
    end

    def build_projection(run, clauses:)
      Contracts::OutcomeProjection.new(run, clauses: clauses, coverage: self, checks: checks)
    end

    def build_disposition(clauses, projection:, planned_uncovered:)
      Contracts::OutcomeDisposition.new(clauses, projection: projection, planned_uncovered: planned_uncovered, checks: checks)
    end
  end
end
