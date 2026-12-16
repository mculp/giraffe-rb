# frozen_string_literal: true

require "json"
require_relative "field_assertions"
require_relative "outcome_language"
require_relative "outcome_register"
require_relative "outcome_implementation"
require_relative "outcome_test_plan"

module PrGraph
  class OutcomeContract
    class OutcomeError < ContractError
      include ContentError
    end

    attr_reader :contract

    def initialize(contract_path: nil, checks: Contracts::FieldAssertions.new(error_class: OutcomeError))
      @checks = checks
      @contract = JSON.parse(File.read(contract_path || default_path))
      @language = build_language
    rescue JSON::ParserError => e
      raise OutcomeError, "invalid outcome contract: #{e.message}"
    end

    def version
      contract.fetch("outcome_contract_version")
    end

    def validate_register!(triage)
      checks.object!(triage, label: "triage brief")
      register = triage["outcome_register"]
      checks.fail!("triage brief is missing outcome_register") unless register.is_a?(Hash)
      build_register(register).projection(version: version)
    end

    def validate_plan!(triage, implementation_plan:, test_plan:)
      register_projection = validate_register!(triage)
      clauses = register_projection.fetch("clause_ids")
      build_implementation.validate!(implementation_plan, clause_ids: clauses)
      register_projection.merge(build_test_plan.projection(test_plan, clause_ids: clauses))
    end

    def read_artifact!(artifact, artifact_path:)
      validate_content_type!(artifact)
      parsed = parse_artifact(artifact, artifact_path: artifact_path)
      checks.object!(parsed, label: "#{artifact['family']} content")
    rescue JSON::ParserError => e
      checks.fail!("#{artifact['family']} content is invalid JSON: #{e.message}")
    end

    private

    attr_reader :checks, :language

    def default_path
      File.expand_path("../../../references/outcome-contract-v1.json", __dir__)
    end

    def parse_artifact(artifact, artifact_path:)
      path = File.join(File.dirname(artifact_path), artifact.fetch("content_ref"))
      JSON.parse(File.binread(path))
    end

    def validate_content_type!(artifact)
      checks.fail!("#{artifact['family']} must use application/json content") unless artifact["content_type"] == "application/json"
    end

    def build_language
      checks.fail!("outcome_contract_version must be 1") unless contract["outcome_contract_version"] == 1
      compile_language
    rescue KeyError, RegexpError => e
      checks.fail!("invalid outcome contract definition: #{e.message}")
    end

    def compile_language
      language = Contracts::OutcomeLanguage.new(contract.fetch("register"), checks: checks)
      validate_sections!
      language
    end

    def validate_sections!
      %w[register implementation_plan test_plan].each do |section|
        checks.fail!("outcome contract is missing #{section}") unless contract[section].is_a?(Hash)
      end
    end

    def build_register(register)
      Contracts::OutcomeRegister.new(register, rules: contract.fetch("register"), language: language, checks: checks)
    end

    def build_implementation
      Contracts::OutcomeImplementation.new(contract.fetch("implementation_plan"), language: language, checks: checks)
    end

    def build_test_plan
      Contracts::OutcomeTestPlan.new(contract.fetch("test_plan"), language: language, checks: checks)
    end
  end
end
