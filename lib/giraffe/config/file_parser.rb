# frozen_string_literal: true

require "json"
require "yaml"
require_relative "../errors"

module Giraffe
  class Config
    # Reads one JSON or YAML configuration file into a string-keyed mapping.
    module FileParser
      def self.parse(path)
        text = File.read(path, encoding: Encoding::UTF_8)
        path.end_with?(".yml", ".yaml") ? parse_yaml(text) : parse_json(text)
      end

      def self.parse_json(text)
        parsed = JSON.parse(text)
        raise Error, "invalid configuration JSON: top-level object required" unless parsed.is_a?(Hash)
        parsed
      rescue JSON::ParserError => e
        raise Error, "invalid configuration JSON: #{e.message}"
      end

      def self.parse_yaml(text)
        parsed = YAML.safe_load(text, aliases: false) || {}
        raise Error, "invalid configuration YAML: top-level mapping required" unless parsed.is_a?(Hash)
        stringify_keys(parsed)
      rescue Psych::Exception => e
        raise Error, "invalid configuration YAML: #{e.message}"
      end

      def self.stringify_keys(value)
        return value.transform_keys(&:to_s).transform_values { |item| stringify_keys(item) } if value.is_a?(Hash)
        value.is_a?(Array) ? value.map { |item| stringify_keys(item) } : value
      end
      private_class_method :parse_json, :parse_yaml
    end
  end
end
