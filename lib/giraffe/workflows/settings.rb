# frozen_string_literal: true

require_relative "contract"

module Giraffe
  module Workflows
    module Settings
      KEYS = %w[workflow workflow_checks workflow_models workflow_tools].freeze
      TOOL_KEYS = %w[version argv inputs outputs capabilities limits].freeze
      OPTIONAL_TOOL_KEYS = %w[role].freeze
      ROLES = %w[selector test_runner check tool].freeze
      PORT = /\A[a-z][a-z0-9_]{0,63}\z/

      def self.validate!(data)
        raise Invalid, "Invalid repository workflow." unless data.fetch("workflow", {}).is_a?(Hash)
        validate_catalog!(checks: data.fetch("workflow_checks", {}), models: data.fetch("workflow_models", []))
        validate_tools!(data.fetch("workflow_tools", {}))
        verify!(data.fetch("workflow_snapshot"), config: data) if data.key?("workflow_snapshot")
      end

      def self.validate_catalog!(checks:, models:)
        raise Invalid, "workflow_checks must map labels to argument arrays" unless checks.is_a?(Hash) && checks.all? { |key, value| check?(key: key, value: value) }
        raise Invalid, "Invalid workflow_models" unless models.is_a?(Array) && models.all? { |v| v.is_a?(String) && v.match?(/\A[a-z0-9][a-z0-9.\-\[\]]{0,99}\z/) }
      end

      # Trusted tools are registered only in the repository's own config file or a pack it extends.
      def self.validate_tools!(tools)
        raise Invalid, "workflow_tools must map labels to tool entries" unless tools.is_a?(Hash)
        tools.each { |label, tool| tool_entry!(label: label, tool: tool) }
      end

      def self.tool_entry!(label:, tool:)
        raise Invalid, "workflow_tools label #{label.inspect} is invalid" unless label.is_a?(String) && label.match?(/\A[\p{L}\p{N} ._\/-]{1,64}\z/)
        problem = tool_problem(tool)
        raise Invalid, "workflow_tools #{label}: #{problem}" if problem
      end

      def self.tool_problem(tool)
        return "entry must be a mapping" unless tool.is_a?(Hash)
        shape_problem(tool) || identity_problem(tool) || role_problem(tool) ||
          ports_problem(tool) || caps_problem(tool["capabilities"]) || limits_problem(tool["limits"])
      end

      def self.shape_problem(tool)
        extra = tool.keys - TOOL_KEYS - OPTIONAL_TOOL_KEYS
        missing = TOOL_KEYS - tool.keys
        return "unknown key(s): #{extra.join(', ')}" if extra.any?
        "missing key(s): #{missing.join(', ')}" if missing.any?
      end

      def self.role_problem(tool)
        return nil unless tool.key?("role")
        "role must be one of #{ROLES.join(', ')}" unless ROLES.include?(tool["role"])
      end

      def self.identity_problem(tool)
        version = tool["version"]
        return "version must be a non-empty string" unless version.is_a?(String) && !version.strip.empty? && !version.include?("\0")
        "argv must be a non-empty array of strings without NUL" unless check?(key: "tool", value: tool["argv"])
      end

      def self.ports_problem(tool)
        %w[inputs outputs].each do |key|
          return "#{key} must be an array of unique names like 'test_list'" unless ports?(tool[key])
        end
        nil
      end

      def self.ports?(names)
        names.is_a?(Array) && names.all? { |n| n.is_a?(String) && n.match?(PORT) } && names.uniq.size == names.size
      end

      def self.caps_problem(caps)
        ok = caps.is_a?(Hash) && caps.keys.sort == %w[network writes] && caps.values.all? { |v| [true, false].include?(v) }
        "capabilities must set network and writes to true or false" unless ok
      end

      def self.limits_problem(limits)
        ok = limits.is_a?(Hash) && limits.keys.sort == %w[max_output_bytes timeout_seconds] && limits.values.all? { |v| v.is_a?(Integer) && v.positive? }
        "limits must set timeout_seconds and max_output_bytes to positive integers" unless ok
      end

      def self.check?(key:, value:)
        return false unless key.is_a?(String) && key.match?(/\A[\p{L}\p{N} ._\/-]{1,64}\z/) && !key.match?(/\ACheck \d+\z/)
        value.is_a?(Array) && !value.empty? && value.all? { |v| v.is_a?(String) && !v.include?("\0") }
      end

      # Plans pinned before declarations were recorded carry neither key.
      def self.verify_settings!(plan)
        if plan.key?("settings_digest") && plan["settings_digest"] != Contract.digest(plan["settings"])
          raise Invalid, "Workflow settings changed since launch; the run keeps the version approved at launch."
        end
        return unless plan.key?("declarations") && plan["declarations"] != Contract.declarations_digest(plan.fetch("settings", {}) || {})
        raise Invalid, "Workflow settings changed: the options this run customizes now differ from those approved at launch."
      end

      def self.verify!(plan, config:)
        raise Invalid, "Invalid workflow snapshot." unless plan.is_a?(Hash) && plan["schema_version"] == 1
        verify_settings!(plan)
        raise Invalid, "The workflow snapshot changed." unless plan["digest"] == Contract.digest(plan.except("digest"))
        raise Invalid, "A pinned check or model setting changed." if plan.key?("execution") && plan["execution"] != Contract.execution(config)
      end
    end
  end
end
