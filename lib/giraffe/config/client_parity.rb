# frozen_string_literal: true

require_relative "../errors"

module Giraffe
  class Config
    # Validates optional client-parity configuration keys so thin and full clients can share config files
    # without loosening strict unknown-key rejection for typos.
    class ClientParity
      COMMAND_LISTS = %w[validate_commands verify_checks].freeze
      OPTIONAL_ARGVS = %w[spec_batch_command notify_command changed_test_command].freeze
      POSITIVE_NUMBERS = %w[poll_seconds wait_timeout].freeze
      POSITIVE_INTS = %w[spec_concurrency input_cap_bytes ticket_image_bytes].freeze
      KEYS = (COMMAND_LISTS + OPTIONAL_ARGVS + POSITIVE_NUMBERS + POSITIVE_INTS +
              %w[spec_paths gh_bin ticket_image_count prior_art]).freeze

      def self.validate!(data) = new(data).validate!

      def initialize(data) = @data = data

      def validate!
        validate_commands!
        validate_numbers!
        validate_strings_and_flags!
      end

      private

      attr_reader :data

      def validate_commands!
        COMMAND_LISTS.each { |key| check_command_list!(key) if data.key?(key) }
        OPTIONAL_ARGVS.each { |key| check_optional_argv!(key) if data.key?(key) }
      end

      def validate_numbers!
        POSITIVE_NUMBERS.each { |key| check_positive_number!(key) if data.key?(key) }
        POSITIVE_INTS.each { |key| check_positive_int!(key) if data.key?(key) }
        check_non_negative_int!("ticket_image_count") if data.key?("ticket_image_count")
      end

      def validate_strings_and_flags!
        check_string_list!("spec_paths") if data.key?("spec_paths")
        check_nonempty_string!("gh_bin") if data.key?("gh_bin")
        check_prior_art! if data.key?("prior_art")
      end

      def check_command_list!(key)
        list = data[key]
        valid = list.is_a?(Array) && list.all? { |argv| argv?(argv) }
        raise Error, "#{key} must be an array of command argument arrays" unless valid
      end

      def check_optional_argv!(key)
        value = data[key]
        raise Error, "#{key} must be a command argument array or null" unless value.nil? || argv?(value)
      end

      def check_positive_number!(key)
        value = data[key]
        raise Error, "#{key} must be positive" unless value.is_a?(Numeric) && value.positive? && value.finite?
      end

      def check_positive_int!(key)
        value = data[key]
        raise Error, "#{key} must be a positive integer" unless value.is_a?(Integer) && value.positive?
      end

      def check_non_negative_int!(key)
        value = data[key]
        raise Error, "#{key} must be a non-negative integer" unless value.is_a?(Integer) && value >= 0
      end

      def check_string_list!(key)
        list = data[key]
        valid = list.is_a?(Array) && list.all? { |item| safe_string?(item) }
        raise Error, "#{key} must be an array of nonempty strings" unless valid
      end

      def check_nonempty_string!(key)
        raise Error, "#{key} must be a non-empty string" unless safe_string?(data[key])
      end

      def check_prior_art!
        value = data["prior_art"]
        raise Error, "prior_art must be a mapping or boolean" unless value.is_a?(Hash) || [true, false].include?(value)
      end

      def argv?(value) = value.is_a?(Array) && value.any? && value.all? { |item| item.is_a?(String) && !item.include?("\0") }
      def safe_string?(value) = value.is_a?(String) && !value.strip.empty? && !value.include?("\0")
    end
  end
end
