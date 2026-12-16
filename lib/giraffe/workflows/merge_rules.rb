# frozen_string_literal: true

module Giraffe
  module Workflows
    # How a narrower scope's value for an option combines with the one it inherited. Each rule answers [value] when the
    # override only adds to the inherited option, or [nil, why] when it would weaken it.
    module MergeRules
      RULES = %w[concat union or pin cap].freeze

      def self.combine(rule:, old:, new_value:)
        return [nil, "uses an unknown merge rule"] unless RULES.include?(rule)
        send("combine_#{rule}", old: old, new_value: new_value)
      end

      def self.combine_concat(old:, new_value:) = [[old, new_value].join("\n")]

      def self.combine_union(old:, new_value:)
        return [(old + new_value).uniq] if (old - new_value).empty? || new_value.any?
        [nil, "removes inherited requirements (#{old.join(', ')})"]
      end

      def self.combine_or(old:, new_value:)
        return [old || new_value] if new_value || !old
        [nil, "turns off a requirement an inherited workflow turned on"]
      end

      def self.combine_pin(old:, new_value:)
        return [old] if old == new_value
        [nil, "changes #{old.inspect}, which an inherited workflow pinned, to #{new_value.inspect}"]
      end

      def self.combine_cap(old:, new_value:)
        return [new_value] unless new_value > old
        [nil, "raises the inherited limit of #{plain(old)} to #{plain(new_value)}"]
      end

      # Prints a whole-valued number without a fraction, as the editor's JavaScript mirror does.
      def self.plain(number) = number.is_a?(Float) && number == number.to_i ? number.to_i : number
    end
  end
end
