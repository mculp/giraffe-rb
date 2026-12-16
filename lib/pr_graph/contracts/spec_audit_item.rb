# frozen_string_literal: true

module PrGraph
  module Contracts
    class SpecAuditItem
      def initialize(checks:, classes:, mutation_results:)
        @checks = checks
        @classes = classes
        @mutation_results = mutation_results
      end

      def validate_proposal!(spec, label:)
        checks.exact_fields!(spec, fields: %w[ref behavior classes patch], label: label)
        ref = validate_spec_identity!(spec, label: label)
        checks.text!(spec["patch"], label: "#{label} patch")
        ref
      end

      def validate!(spec, label:)
        checks.exact_fields!(spec, fields: %w[ref behavior classes mutation], label: label)
        ref = validate_spec_identity!(spec, label: label)

        validate_mutation!(spec["mutation"], label: "#{label} mutation")
        ref
      end

      private

      attr_reader :checks, :classes, :mutation_results

      def validate_spec_identity!(spec, label:)
        ref = validate_ref!(spec["ref"], label: label)
        checks.text!(spec["behavior"], label: "#{label} behavior")
        validate_classes!(checks.array!(spec["classes"], label: "#{label} classes"), label: label)
        ref
      end

      def validate_ref!(value, label:)
        ref = checks.text!(value, label: "#{label} ref")
        checks.fail!("#{label} ref must be path:line, got #{ref}") unless ref.match?(/\A\S+:\d+\z/)
        ref
      end

      def validate_classes!(values, label:)
        unknown = values - classes
        checks.fail!("#{label} has unknown class(es) #{unknown.join(', ')}; use #{classes.join(', ')}") if unknown.any?
        checks.fail!("#{label} repeats a class") if values.uniq.size != values.size
      end

      def validate_mutation!(mutation, label:)
        checks.exact_fields!(mutation, fields: %w[change result], label: label)
        checks.text!(mutation["change"], label: "#{label} change")
        return if mutation_results.include?(mutation["result"])

        checks.fail!("#{label} result must be one of #{mutation_results.join(', ')}")
      end
    end
  end
end
