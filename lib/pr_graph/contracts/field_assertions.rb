# frozen_string_literal: true

require "time"
require_relative "../../../scripts/event_log"

module PrGraph
  module Contracts
    class FieldAssertions
      def initialize(error_class:)
        @error_class = error_class
      end

      def fail!(message)
        raise error_class, message
      end

      def object!(value, label:)
        fail!("#{label} must be a JSON object") unless value.is_a?(Hash)
        value
      end

      def exact_fields!(value, fields:, label:)
        missing, unknown = key_differences(object!(value, label: label), fields: fields)
        fail!("#{label} is missing field(s): #{missing.join(', ')}") if missing.any?
        fail!("#{label} contains unknown field(s): #{unknown.join(', ')}") if unknown.any?
      end

      def exact_keys!(value, fields:, label:)
        missing, unknown = key_differences(object!(value, label: label), fields: fields)
        fail!("#{label} missing field(s): #{missing.join(', ')}") if missing.any?
        fail!("#{label} has unknown field(s): #{unknown.join(', ')}") if unknown.any?
      end

      def array!(value, label:)
        fail!("#{label} must be an array") unless value.is_a?(Array)
        value
      end

      def nonempty_array!(value, label:)
        fail!("#{label} must be a non-empty array") unless value.is_a?(Array) && !value.empty?
        value
      end

      def populated_array!(value, label:)
        array!(value, label: label)
        fail!("#{label} must not be empty") if value.empty?
        value
      end

      def text!(value, label:)
        fail!("#{label} must be non-empty text") unless value.is_a?(String) && !value.strip.empty?
        value
      end

      def identity!(value, label:)
        fail!("#{label} is missing") unless value.is_a?(String) && !value.empty? && !value.match?(/[\r\n]/)
      end

      def uuid!(value, label:)
        pattern!(value, pattern: EventLog::UUID, label: label)
      end

      def git_sha!(value, label:)
        pattern!(value, pattern: EventLog::GIT_SHA, label: label)
      end

      def sha256!(value, label:)
        pattern!(value, pattern: /\A[0-9a-f]{64}\z/, label: label)
      end

      def timestamp!(value, label:)
        identity!(value, label: label)
        parsed = Time.iso8601(value)
        fail!("#{label} must be UTC") unless parsed.utc_offset.zero? && value.end_with?("Z")
      rescue ArgumentError
        fail!("#{label} is invalid")
      end

      def duplicates(values)
        values.tally.select { |_, count| count > 1 }.keys
      end

      private

      attr_reader :error_class

      def pattern!(value, pattern:, label:)
        fail!("#{label} is invalid") unless value.is_a?(String) && value.match?(pattern)
      end

      def key_differences(value, fields:)
        keys = value.keys
        [fields - keys, keys - fields]
      end
    end
  end
end
