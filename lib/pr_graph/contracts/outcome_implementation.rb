# frozen_string_literal: true

require_relative "outcome_implementation_evidence"

module PrGraph
  module Contracts
    class OutcomeImplementation
      def initialize(rules, language:, checks:, evidence_class: OutcomeImplementationEvidence)
        @rules = rules
        @language = language
        @checks = checks
        @evidence = evidence_class.new(rules, checks: checks)
      end

      def validate!(plan, clause_ids:)
        checks.exact_fields!(plan, fields: ["steps"], label: "implementation plan")
        steps = checks.populated_array!(plan["steps"], label: "implementation plan steps")
        ids = steps.map.with_index { |step, index| validate_step!(step, label: "implementation step #{index + 1}", clause_ids: clause_ids) }
        duplicates = checks.duplicates(ids)
        checks.fail!("implementation plan contains duplicate step id(s): #{duplicates.join(', ')}") if duplicates.any?
      end

      private

      attr_reader :rules, :language, :checks, :evidence

      def validate_step!(step, label:, clause_ids:)
        checks.exact_fields!(step, fields: rules.fetch("step_fields"), label: label)
        validate_intent!(step, label: label)
        validate_outcomes!(step["outcome_ids"], label: label, clause_ids: clause_ids)
        evidence.validate!(step, label: label)
        step["id"]
      end

      def validate_intent!(step, label:)
        language.id!(step["id"], label: "#{label} id")
        checks.fail!("#{label} classification must be CONFORM, EXTEND, or AMEND") unless rules.fetch("classifications").include?(step["classification"])
        checks.text!(step["intent"], label: "#{label} intent")
      end

      def validate_outcomes!(ids, label:, clause_ids:)
        checks.populated_array!(ids, label: "#{label} outcome_ids").each do |id|
          language.clause_id!(id, label: "#{label} outcome", clause_ids: clause_ids)
        end
      end
    end
  end
end
