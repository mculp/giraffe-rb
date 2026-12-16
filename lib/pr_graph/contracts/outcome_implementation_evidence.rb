# frozen_string_literal: true

module PrGraph
  module Contracts
    class OutcomeImplementationEvidence
      def initialize(rules, checks:)
        @rules = rules
        @checks = checks
      end

      def validate!(step, label:)
        items = checks.populated_array!(step["evidence"], label: "#{label} evidence")
        items.each_with_index { |item, index| validate_item!(item, label: "#{label} evidence #{index + 1}") }
        validate_roles!(items, classification: step["classification"], label: label)
      end

      private

      attr_reader :rules, :checks

      def validate_roles!(items, classification:, label:)
        actual_roles = items.reject { |item| item["kind"] == "gap" }.map { |item| item["role"] }
        missing_roles = rules.fetch("required_roles").fetch(classification) - actual_roles
        checks.fail!("#{label} #{classification} is missing actual evidence role(s): #{missing_roles.join(', ')}") if missing_roles.any?
      end

      def validate_item!(item, label:)
        checks.object!(item, label: label)
        return validate_gap!(item, label: label) if item["kind"] == "gap"

        validate_actual!(item, label: label)
      end

      def validate_gap!(item, label:)
        checks.exact_fields!(item, fields: rules.fetch("gap_evidence_fields"), label: label)
        checks.fail!("#{label} role must be gap") unless item["role"] == "gap"
        checks.text!(item["reason"], label: "#{label} reason")
        searched = checks.populated_array!(item["searched"], label: "#{label} searched")
        searched.each { |source| checks.text!(source, label: "#{label} searched source") }
      end

      def validate_actual!(item, label:)
        checks.exact_fields!(item, fields: rules.fetch("actual_evidence_fields"), label: label)
        checks.fail!("#{label} has unsupported evidence kind #{item['kind'].inspect}") unless rules.fetch("actual_evidence_kinds").include?(item["kind"])
        checks.fail!("#{label} has unsupported evidence role #{item['role'].inspect}") unless actual_role?(item["role"])
        checks.text!(item["ref"], label: "#{label} ref")
        checks.text!(item["claim"], label: "#{label} claim")
      end

      def actual_role?(role)
        rules.fetch("roles").include?(role) && role != "gap"
      end
    end
  end
end
