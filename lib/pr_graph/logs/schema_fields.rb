# frozen_string_literal: true

require "time"
require_relative "errors"

module PrGraph
  module Logs
    class SchemaFields
      CHECKS = {
        "string" => ->(value) { value.is_a?(String) }, "integer" => ->(value) { value.is_a?(Integer) },
        "number" => ->(value) { value.is_a?(Numeric) }, "boolean" => ->(value) { value == true || value == false },
        "array" => ->(value) { value.is_a?(Array) }, "null" => ->(value) { value.nil? }
      }.freeze

      def initialize(types:, formats:, label:, format_value: ->(_value) { true })
        @types, @formats, @label, @format_value = types, formats, label, format_value
      end

      def validate(name, value:, rules:)
        validate_type(name, value: value, rules: rules)
        validate_bounds(name, value: value, rules: rules)
        validate_items(name, value: value, rules: rules) if value.is_a?(Array) && rules["items"]
        validate_format(name, value: value, format: rules["format"]) if rules["format"] && format_value.call(value)
      end

      def validate_format(name, value:, format:)
        predicate = formats.fetch(format) { raise ContractError, "#{label}contract uses unknown format #{format}" }
        raise ContractError, "#{name} has invalid #{format} format" unless predicate.call(value)
      rescue ArgumentError
        raise ContractError, "#{name} has invalid #{format} format"
      end

      private

      attr_reader :types, :formats, :label, :format_value

      def validate_type(name, value:, rules:)
        allowed = Array(rules["type"])
        raise ContractError, "#{name} must have type #{allowed.join(' or ')}" unless allowed.any? { |type| matches?(type, value: value) }
        raise ContractError, "#{name} must equal #{rules['const']}" if rules.key?("const") && value != rules["const"]
        raise ContractError, "#{name} must be one of #{rules['enum'].join(', ')}" if rules["enum"] && !rules["enum"].include?(value)
      end

      def matches?(type, value:)
        raise ContractError, "#{label}contract uses unknown type #{type}" unless types.include?(type)
        CHECKS.fetch(type).call(value)
      end

      def validate_bounds(name, value:, rules:)
        if rules["minimum"] && value.is_a?(Numeric) && value < rules["minimum"]
          raise ContractError, "#{name} must be at least #{rules['minimum']}"
        end
        raise ContractError, "#{name} must not be empty" if rules["min_length"] && value.respond_to?(:length) && value.length < rules["min_length"]
      end

      def validate_items(name, value:, rules:)
        value.each { |item| validate("#{name} item", value: item, rules: rules.fetch("items")) }
      end
    end

    class RecordSchema
      def initialize(contract, fields:, label: "")
        @contract, @fields, @label = contract, fields, label
      end

      def validate(event)
        raise ContractError, "#{label}event must be a JSON object" unless event.is_a?(Hash)
        spec = event_spec(event["e"])
        check_keys(event, spec: spec)
        properties(spec).each { |key, rules| fields.validate(key, value: event[key], rules: rules) if event.key?(key) }
        true
      end

      def validate_payload(payload)
        raise ContractError, "#{label}payload must be a JSON object" unless payload.is_a?(Hash)
        collisions = payload.keys & (envelope.fetch("properties").keys - ["e"])
        raise ContractError, "#{label}payload may not set envelope field(s): #{collisions.join(', ')}" if collisions.any?
        raise ContractError, "#{label}payload must include e" unless payload["e"]
      end

      private

      attr_reader :contract, :fields, :label

      def envelope = contract.fetch("envelope")

      def event_spec(name)
        contract.fetch("events").fetch(name) { raise ContractError, "unknown #{label}event type #{name.inspect}" }
      end

      def properties(spec)
        envelope.fetch("properties").merge(contract.fetch("common_properties", {})).merge(spec.fetch("properties"))
      end

      def check_keys(event, spec:)
        missing = (envelope.fetch("required") + spec.fetch("required")) - event.keys
        raise ContractError, "missing required field(s): #{missing.join(', ')}" if missing.any?
        unknown = event.keys - properties(spec).keys
        raise ContractError, "unknown field(s) for #{event['e']}: #{unknown.join(', ')}" if unknown.any?
      end
    end
  end
end
