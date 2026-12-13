# frozen_string_literal: true

require_relative "contract"

module Giraffe
  module Workflows
    module Settings
      KEYS = %w[workflow workflow_checks workflow_models].freeze

      def self.validate!(data)
        raise Invalid, "Invalid repository workflow." unless data.fetch("workflow", {}).is_a?(Hash)
        validate_catalog!(data.fetch("workflow_checks", {}), data.fetch("workflow_models", []))
        return unless data.key?("workflow_snapshot")
        plan = data.fetch("workflow_snapshot")
        verify!(plan, data)
      end

      def self.validate_catalog!(checks, models)
        raise Invalid, "workflow_checks must map labels to argument arrays" unless checks.is_a?(Hash) && checks.all? { |key, value| check?(key, value) }
        raise Invalid, "Invalid workflow_models" unless models.is_a?(Array) && models.all? { |v| v.is_a?(String) && v.match?(/\A[a-z0-9][a-z0-9.\-\[\]]{0,99}\z/) }
      end

      def self.check?(key, value)
        return false unless key.is_a?(String) && key.match?(/\A[\p{L}\p{N} ._\/-]{1,64}\z/) && !key.match?(/\ACheck \d+\z/)
        value.is_a?(Array) && !value.empty? && value.all? { |v| v.is_a?(String) && !v.include?("\0") }
      end

      def self.verify!(plan, config)
        raise Invalid, "Invalid workflow snapshot." unless plan.is_a?(Hash) && plan["schema_version"] == 1
        raise Invalid, "The workflow snapshot changed." unless plan["digest"] == Contract.digest(plan.except("digest"))
        raise Invalid, "A pinned check or model setting changed." if plan.key?("execution") && plan["execution"] != Contract.execution(config)
      end
    end
  end
end
