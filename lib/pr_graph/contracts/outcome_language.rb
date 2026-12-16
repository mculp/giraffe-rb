# frozen_string_literal: true

module PrGraph
  module Contracts
    class OutcomeLanguage
      def initialize(register, checks:)
        @checks = checks
        @id_pattern = Regexp.new(register.fetch("id_pattern"))
        @mechanism_patterns = register.fetch("mechanism_patterns").map { |pattern| Regexp.new(pattern, Regexp::IGNORECASE) }
      end

      def id!(value, label:)
        checks.text!(value, label: label)
        checks.fail!("#{label} has invalid format") unless value.match?(id_pattern)
      end

      def clause_id!(value, label:, clause_ids:)
        id!(value, label: label)
        checks.fail!("#{label} references unknown outcome clause #{value}") unless clause_ids.include?(value)
      end

      def mechanism_free!(value, label:)
        checks.text!(value, label: label)
        pattern = mechanism_patterns.find { |candidate| value.match?(candidate) }
        checks.fail!("#{label} names an implementation mechanism: #{value[pattern]}") if pattern
      end

      private

      attr_reader :checks, :id_pattern, :mechanism_patterns
    end
  end
end
