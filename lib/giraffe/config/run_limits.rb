# frozen_string_literal: true

require_relative "../errors"

module Giraffe
  class Config
    # Validates un-resettable run-level safety ceilings (wall-clock time, model calls, and BUILD attempts).
    class RunLimits
      POSITIVE_INTS = %w[max_model_calls max_build_attempts].freeze

      def self.validate!(data) = new(data).validate!

      def initialize(data) = @data = data

      def validate!
        validate_seconds!
        POSITIVE_INTS.each { |key| validate_int!(key) }
      end

      private

      attr_reader :data

      def validate_seconds!
        return unless data.key?("max_run_seconds")
        value = data["max_run_seconds"]
        raise Error, "max_run_seconds must be positive" unless value.is_a?(Numeric) && value.positive? && value.finite?
      end

      def validate_int!(key)
        return unless data.key?(key)
        value = data[key]
        raise Error, "#{key} must be a positive integer" unless value.is_a?(Integer) && value.positive?
      end
    end
  end
end
