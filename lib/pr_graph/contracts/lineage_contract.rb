# frozen_string_literal: true

require "json"
require_relative "field_assertions"
require_relative "../../../scripts/artifact_log"

module PrGraph
  class LineageContract
    class LineageError < ContractError; end

    attr_reader :contract

    def initialize(contract_path: nil, artifact_log: ArtifactLog.new, checks: Contracts::FieldAssertions.new(error_class: LineageError))
      @artifact_log = artifact_log
      @checks = checks
      @contract = load_contract(contract_path || default_path)
      validate_contract!
    end

    def version
      contract.fetch("lineage_contract_version")
    end

    def candidate_dependent?(family)
      contract.fetch("families").fetch(family).fetch("candidate_dependent")
    rescue KeyError
      checks.fail!("unknown lineage family #{family}")
    end

    def validate_artifact!(artifact)
      family = artifact.fetch("family")
      return true unless candidate_dependent?(family)

      validate_candidate!(artifact, family: family)
      true
    end

    def trigger_node
      contract.dig("invalidation", "trigger_node")
    end

    def source_family
      contract.dig("invalidation", "source_family")
    end

    private

    attr_reader :artifact_log, :checks

    def load_contract(path)
      JSON.parse(File.read(path))
    rescue JSON::ParserError => e
      raise LineageError, "invalid lineage contract: #{e.message}"
    end

    def default_path
      File.expand_path("../../../references/lineage-contract-v1.json", __dir__)
    end

    def validate_candidate!(artifact, family:)
      candidate = artifact["candidate_sha"]
      unless candidate.is_a?(String) && candidate.match?(EventLog::GIT_SHA)
        checks.fail!("candidate-dependent artifact #{family} requires a full candidate SHA")
      end
      checks.fail!("candidate-dependent artifact #{family} must consume its candidate SHA") if family != source_family && artifact["input_sha"] != candidate
    end

    def validate_contract!
      checks.fail!("lineage_contract_version must be 1") unless contract["lineage_contract_version"] == 1
      validate_compatibility!
    rescue KeyError => e
      checks.fail!("invalid lineage contract definition: #{e.message}")
    end

    def validate_compatibility!
      validate_versions!
      validate_families!
      validate_source!
    end

    def validate_versions!
      unless contract["execution_contract_version"] == artifact_log.contract.fetch("execution_contract_version")
        checks.fail!("lineage execution contract version mismatch")
      end
      checks.fail!("lineage artifact contract version mismatch") unless contract["artifact_contract_version"] == artifact_log.version
    end

    def validate_families!
      families = contract.fetch("families")
      artifact_families = artifact_log.contract.fetch("families").keys.sort
      checks.fail!("lineage families do not match artifact contract") unless families.keys.sort == artifact_families
      families.each { |family, rules| validate_policy!(rules, family: family) }
    end

    def validate_policy!(rules, family:)
      return if rules.keys == ["candidate_dependent"] && [true, false].include?(rules["candidate_dependent"])

      checks.fail!("invalid candidate policy for #{family}")
    end

    def validate_source!
      checks.fail!("lineage source family is unknown") unless contract.fetch("families").key?(source_family)
      source_nodes = artifact_log.contract.dig("families", source_family, "nodes")
      checks.fail!("lineage source family does not belong to trigger node") unless source_nodes.include?(trigger_node)
    end
  end
end
