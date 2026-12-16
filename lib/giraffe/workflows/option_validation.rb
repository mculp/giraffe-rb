# frozen_string_literal: true

require_relative "contract"

module Giraffe
  module Workflows
    # Validates one option value against a node's declaration limits. Engine policy
    # (registered tools, read-only permissions, configured models and budgets) is enforced here.
    module OptionValidation
      def self.error(config:, limits:, value:)
        return model_error(config: config, value: value) if limits[:models]
        return budget_error(config: config, value: value) if limits[:budget]
        return boolean_error(value) if limits[:boolean]
        return tools_error(config: config, limits: limits, value: value) if limits[:tools]
        choices_or_text_error(limits: limits, value: value)
      end

      def self.choices_or_text_error(limits:, value:)
        return choices_error(limits: limits, value: value) if limits[:choices]
        return list_error(limits: limits, items: value) if limits[:item_max]
        "enter instructions of up to #{limits[:max]} characters." unless text?(value, max: limits[:max])
      end

      def self.model_error(config:, value:)
        "select a configured model." unless Contract.models(config).include?(value)
      end

      def self.budget_error(config:, value:)
        "stay within the configured per-call budget." unless value.is_a?(Numeric) && value.positive? && value <= config["call_budget_usd"]
      end

      def self.boolean_error(value)
        "use true or false." unless [true, false].include?(value)
      end

      def self.choices_error(limits:, value:)
        allowed = limits[:choices]
        return multi_choice_error(allowed: allowed, value: value) if limits[:multi]
        "choose one of #{allowed.join(', ')}." unless value.is_a?(String) && allowed.include?(value)
      end

      def self.multi_choice_error(allowed:, value:)
        return if value.is_a?(Array) && !value.empty? && value.uniq == value && value.all? { |v| allowed.include?(v) }
        "choose 1 or more unique values from #{allowed.join(', ')}."
      end

      def self.tools_error(config:, limits:, value:)
        registered = Contract.tools(config)
        return "list 1–#{limits[:max]} unique registered tools." unless valid_tool_list?(value: value, max: limits[:max], registered: registered)
        return unless limits[:read_only] && value.any? { |label| registered.dig(label, "capabilities", "writes") == true }
        "cannot use a tool with write capability on a read-only step."
      end

      def self.valid_tool_list?(value:, max:, registered:)
        value.is_a?(Array) && value.size.between?(1, max) && value.uniq == value && value.all? { |label| registered.key?(label) }
      end

      def self.list_error(limits:, items:)
        return if items.is_a?(Array) && items.size.between?(1, limits[:max]) && items.uniq == items && items.all? { |s| line?(s, max: limits[:item_max]) }
        "list 1–#{limits[:max]} unique single-line entries of up to #{limits[:item_max]} characters."
      end

      def self.text?(value, max:) = value.is_a?(String) && !value.strip.empty? && value.size <= max
      def self.line?(text, max:) = text.is_a?(String) && text == text.strip && text.size.between?(1, max) && !text.match?(/[[:cntrl:]]/)
    end
  end
end
