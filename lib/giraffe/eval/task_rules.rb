# frozen_string_literal: true

require_relative "../errors"

module Giraffe
  module Eval
    # What a task row must hold.
    module TaskRules
      SHA = /\A\h{40}\z/
      ID = /\A[a-z0-9][a-z0-9_]{0,63}\z/
      TEST_PATH = %r{\Atests/[A-Za-z0-9_/]+_test\.rb\z}

      def self.check!(fields)
        problem = identity(fields) || pins(fields) || tests(fields) || limits(fields)
        raise Error, "suite task #{fields[:id].inspect}: #{problem}" if problem
      end

      def self.identity(fields)
        return "id must be lowercase letters, digits and underscores" unless ID.match?(fields[:id].to_s)
        "title and prompt must be text" unless fields.values_at(:title, :prompt).all? { |text| text.is_a?(String) && !text.strip.empty? }
      end

      def self.pins(fields)
        "base_sha and solution_sha must be full commit ids" unless fields.values_at(:base_sha, :solution_sha).all? { |sha| SHA.match?(sha.to_s) }
      end

      def self.tests(fields)
        paths = fields[:grade_tests]
        "grade_tests must list tests/*_test.rb files" unless paths.is_a?(Array) && paths.any? && paths.all? { |path| TEST_PATH.match?(path.to_s) }
      end

      def self.limits(fields)
        cost, seconds = fields.values_at(:max_cost_usd, :timeout_sec)
        return "max_cost_usd must be positive" unless cost.is_a?(Numeric) && cost.positive?
        "timeout_sec must be a positive integer" unless seconds.is_a?(Integer) && seconds.positive?
      end

      private_class_method :identity, :pins, :tests, :limits
    end
  end
end
