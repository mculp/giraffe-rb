# frozen_string_literal: true

require_relative "../errors"

module Giraffe
  class Config
    module CheckCommands
      STRING_LISTS = %w[ignored_checks screen_check_paths].freeze

      def self.validate!(data)
        %w[checks lint screen_checks unsandboxed_checks].each { |key| validate_commands!(data, key: key) }
        validate_string_lists!(data)
        declared = data.fetch("checks", []) + data.fetch("lint", [])
        raise Error, "unsandboxed_checks must match argv declared in checks or lint" unless (data.fetch("unsandboxed_checks", []) - declared).empty?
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

      private_class_method :valid?, :validate_commands!, :validate_string_lists!, :nonempty_strings?
    end
  end
end
