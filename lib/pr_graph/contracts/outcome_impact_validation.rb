# frozen_string_literal: true

module PrGraph
  module Contracts
    class OutcomeImpactValidation
      def initialize(impact, clauses:, contract:, checks:)
        @impact = impact
        @clauses = clauses
        @contract = contract
        @checks = checks
      end

      def validate!(artifacts)
        validate_header!
        items = checks.array!(impact["clauses"], label: "outcome impact clauses")
        validate_clause_set!(validated_ids(items, artifacts: artifacts))
        true
      end

      private

      attr_reader :impact, :clauses, :contract, :checks

      def validate_header!
        version = contract.fetch("outcome_coverage_version")
        checks.exact_fields!(impact, fields: %w[outcome_coverage_version node attempt_id clauses], label: "outcome impact")
        checks.fail!("outcome impact version must be #{version}") unless impact["outcome_coverage_version"] == version
        checks.fail!("outcome impact node is invalid") unless impact["node"].is_a?(String) && !impact["node"].empty?
        checks.fail!("outcome impact attempt is invalid") unless impact["attempt_id"].is_a?(String) && impact["attempt_id"].match?(EventLog::UUID)
      end

      def validated_ids(items, artifacts:)
        by_id = artifacts.to_h { |artifact| [artifact.fetch("artifact_id"), artifact] }
        items.map.with_index { |item, index| validate_item!(item, label: "outcome impact item #{index + 1}", artifacts: by_id) }
      end

      def validate_item!(item, label:, artifacts:)
        checks.exact_fields!(item, fields: %w[outcome_id status evidence], label: label)
        id = item["outcome_id"]
        checks.fail!("#{label} names unknown outcome clause #{id.inspect}") unless clauses.include?(id)
        validate_evidence!(item, label: label, artifacts: artifacts)
        id
      end

      def validate_evidence!(item, label:, artifacts:)
        status = item["status"]
        checks.fail!("#{label} has unsupported status #{status.inspect}") unless contract.fetch("impact_statuses").include?(status)
        evidence = checks.array!(item["evidence"], label: "#{label} evidence")
        validate_evidence_presence!(evidence, status: status, label: label)
        validate_references!(item, label: label, artifacts: artifacts)
      end

      def validate_evidence_presence!(evidence, status:, label:)
        if %w[advanced contradicted].include?(status)
          checks.fail!("#{label} requires actual evidence") if evidence.empty?
        elsif evidence.any? && !(impact["node"] == "BUILD" && status == "unchanged")
          checks.fail!("#{label} #{status} must not imply evidence")
        end
      end

      def validate_references!(item, label:, artifacts:)
        ids = item["evidence"].map { |reference| validated_reference_id(reference, item: item, artifacts: artifacts, label: label) }
        checks.fail!("#{label} contains duplicate evidence artifact(s)") unless ids.uniq == ids
      end

      def validated_reference_id(reference, item:, artifacts:, label:)
        artifact = artifact_for(reference, artifacts: artifacts, label: label)
        validate_reference!(artifact, reference: reference, outcome_id: item["outcome_id"], label: label)
        reference["artifact_id"]
      end

      def artifact_for(reference, artifacts:, label:)
        checks.exact_fields!(reference, fields: %w[artifact_id perspective], label: "#{label} evidence")
        artifact = artifacts[reference["artifact_id"]]
        checks.fail!("#{label} references unknown evidence artifact #{reference['artifact_id']}") unless artifact
        artifact
      end

      def validate_reference!(artifact, reference:, outcome_id:, label:)
        unless artifact["node"] == impact["node"] && artifact["attempt_id"] == impact["attempt_id"]
          checks.fail!("#{label} evidence belongs to another node attempt")
        end
        checks.fail!("#{label} evidence perspective mismatch") unless artifact["perspective"] == reference["perspective"]
        checks.fail!("#{label} evidence does not name #{outcome_id}") unless artifact.fetch("covered_outcomes").include?(outcome_id)
      end

      def validate_clause_set!(seen)
        duplicates = checks.duplicates(seen)
        checks.fail!("outcome impact contains duplicate clause(s): #{duplicates.join(', ')}") if duplicates.any?
        missing = clauses - seen
        checks.fail!("outcome impact leaves clause(s) undeclared: #{missing.join(', ')}") if missing.any?
      end
    end
  end
end
