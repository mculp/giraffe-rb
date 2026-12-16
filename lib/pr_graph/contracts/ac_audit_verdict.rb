# frozen_string_literal: true

module PrGraph
  module Contracts
    class AcAuditVerdict
      def initialize(checks:)
        @checks = checks
      end

      def validate!(item, fields:, label:)
        checks.object!(item, label: label)
        verdict = item["verdict"]
        checks.exact_fields!(item, fields: verdict_fields(verdict, fields: fields, label: label), label: label)
        return validate_evidence!(item["evidence"], label: label) if verdict == "met"

        checks.text!(item["reason"], label: "#{label} reason")
      end

      private

      attr_reader :checks

      def verdict_fields(verdict, fields:, label:)
        fields.fetch(verdict) { checks.fail!("#{label} verdict must be one of #{fields.keys.join(', ')}") }
      end

      def validate_evidence!(value, label:)
        evidence = checks.array!(value, label: "#{label} evidence")
        checks.fail!("#{label} evidence must be a non-empty array") if evidence.empty?
        evidence.each_with_index { |entry, index| validate_evidence_entry!(entry, label: "#{label} evidence #{index + 1}") }
      end

      def validate_evidence_entry!(entry, label:)
        checks.exact_fields!(entry, fields: %w[ref note], label: label)
        checks.text!(entry["ref"], label: "#{label} ref")
        checks.text!(entry["note"], label: "#{label} note")
      end
    end
  end
end
