# frozen_string_literal: true

require_relative "../errors"

module Giraffe
  class Config
    module CheckCommands
      def self.validate!(data)
        %w[checks lint screen_checks unsandboxed_checks].each do |key|
          raise Error, "#{key} must be an array of command argument arrays" unless valid?(data.fetch(key, []))
        end
        declared = data.fetch("checks", []) + data.fetch("lint", [])
        raise Error, "unsandboxed_checks must match argv declared in checks or lint" unless (data.fetch("unsandboxed_checks", []) - declared).empty?
      end

      def self.valid?(commands)
        commands.is_a?(Array) && commands.all? do |argv|
          argv.is_a?(Array) && argv.any? && argv.all? { |value| value.is_a?(String) && !value.include?("\0") }
        end
      end

      private_class_method :valid?
    end
  end
end
