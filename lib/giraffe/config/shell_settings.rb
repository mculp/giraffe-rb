# frozen_string_literal: true

require_relative "../errors"

module Giraffe
  class Config
    # Validates BUILD shell sandbox mode, role allowlist, writable paths, and network domain patterns.
    class ShellSettings
      MODES = %w[strict standard off].freeze
      DOMAIN = /\A(\*|(\*\.)?[a-zA-Z0-9](?:[a-zA-Z0-9-]*[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]*[a-zA-Z0-9])?)*)\z/
      DOMAIN_ERROR = "shell_domains entries must be hostnames, *.subdomain wildcards, or * (not URLs)"

      def self.validate!(data) = new(data).validate!

      def initialize(data) = @data = data

      def validate!
        validate_mode!
        validate_string_list!("shell_roles")
        validate_string_list!("shell_writes")
        validate_domains!
      end

      private

      attr_reader :data

      def validate_mode!
        mode = data.fetch("build_sandbox", "standard")
        raise Error, "build_sandbox must be strict, standard, or off" unless MODES.include?(mode)
      end

      def validate_string_list!(key)
        return unless data.key?(key)
        list = data[key]
        raise Error, "#{key} must be an array of nonempty strings" unless nonempty_strings?(list)
      end

      def validate_domains!
        return unless data.key?("shell_domains")
        domains = data["shell_domains"]
        raise Error, DOMAIN_ERROR unless nonempty_strings?(domains) && domains.all? { |entry| entry.match?(DOMAIN) }
      end

      def nonempty_strings?(list)
        list.is_a?(Array) && list.all? { |item| item.is_a?(String) && !item.strip.empty? }
      end
    end
  end
end
