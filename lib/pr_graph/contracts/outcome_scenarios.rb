# frozen_string_literal: true

module PrGraph
  module Contracts
    # The browser scenarios of a test plan. Each one names the outcomes it shows, the steps a browser takes and what
    # a person would see, so that REVIEW-APP can run it on the deployed candidate and hold its result to the plan.
    class OutcomeScenarios
      def initialize(rules, language:, checks:)
        @rules, @language, @checks = rules, language, checks
      end

      def validate!(scenarios, clause_ids:)
        checks.array!(scenarios, label: "test plan scenarios")
        validate_count!(scenarios)
        scenarios.each_with_index { |scenario, index| validate_scenario!(scenario, label: "scenario #{index + 1}", clause_ids: clause_ids) }
        validate_unique!(scenarios)
      end

      private

      attr_reader :rules, :language, :checks

      def validate_count!(scenarios)
        limit = rules.fetch("max_scenarios")
        checks.fail!("test plan has #{scenarios.length} scenarios; keep the #{limit} that matter most") if scenarios.length > limit
      end

      def validate_scenario!(scenario, label:, clause_ids:)
        checks.exact_fields!(scenario, fields: rules.fetch("scenario_fields"), label: label)
        %w[id name expected].each { |field| checks.text!(scenario[field], label: "#{label} #{field}") }
        text_list!(scenario["steps"], label: "#{label} steps")
        text_list!(scenario["outcome_ids"], label: "#{label} outcome_ids")
        scenario["outcome_ids"].each { |id| language.clause_id!(id, label: label, clause_ids: clause_ids) }
      end

      def text_list!(values, label:)
        checks.populated_array!(values, label: label).each { |value| checks.text!(value, label: label) }
      end

      def validate_unique!(scenarios)
        repeated = checks.duplicates(scenarios.map { |scenario| scenario["id"] })
        checks.fail!("test plan repeats scenario id(s): #{repeated.join(', ')}") if repeated.any?
      end
    end
  end
end
