# frozen_string_literal: true

require_relative "../errors"

module Giraffe
  class Config
    module CheckCommands
      STRING_LISTS = %w[ignored_checks screen_check_paths].freeze

      def self.validate!(data)
        %w[checks lint build_commands screen_checks unsandboxed_checks setup_commands].each { |key| validate_commands!(data, key: key) }
        validate_string_lists!(data)
        validate_check_env!(data)
        declared = data.fetch("checks", []) + data.fetch("lint", []) + data.fetch("build_commands", [])
        raise Error, "unsandboxed_checks must match argv declared in checks or lint" unless (data.fetch("unsandboxed_checks", []) - declared).empty?
      end

      def self.validate_check_env!(data)
        return unless data.key?("check_env")
        env = data["check_env"]
        valid = env.is_a?(Hash) && env.all? { |key, value| valid_env_entry?(key: key, value: value) }
        raise Error, "check_env must map environment variable names to string values" unless valid
      end

      def self.valid_env_entry?(key:, value:)
        key.is_a?(String) && !key.strip.empty? && !key.include?("=") && !key.include?("\0") &&
          value.is_a?(String) && !value.include?("\0")
      end

      def self.validate_commands!(data, key:)
        raise Error, "#{key} must be an array of command argument arrays" unless valid?(data.fetch(key, []))
      end

      def self.validate_string_lists!(data)
        STRING_LISTS.each do |key|
          next unless data.key?(key)
          list = data[key]
          raise Error, "#{key} must be an array of nonempty strings" unless nonempty_strings?(list)
        end
      end

      def self.nonempty_strings?(list)
        list.is_a?(Array) && list.all? { |item| item.is_a?(String) && !item.strip.empty? && !item.include?("\0") }
      end

      def self.valid?(commands)
        commands.is_a?(Array) && commands.all? do |argv|
          argv.is_a?(Array) && argv.any? && argv.all? { |value| value.is_a?(String) && !value.include?("\0") }
        end
      end

      private_class_method :valid?, :validate_commands!, :validate_string_lists!, :nonempty_strings?,
                           :validate_check_env!, :valid_env_entry?
    end
  end
end
