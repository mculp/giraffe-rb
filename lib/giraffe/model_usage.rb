# frozen_string_literal: true

module Giraffe
  module ModelUsage
    TOKEN_FIELDS = %w[input_tokens output_tokens cache_creation_input_tokens cache_read_input_tokens].freeze

    def self.valid_cost?(cost) = cost.is_a?(Numeric) && cost.finite? && cost >= 0

    def self.tokens(usage)
      return {} unless usage.is_a?(Hash)
      usage.slice(*TOKEN_FIELDS).select { |_name, count| count.is_a?(Integer) && count >= 0 }
    end
  end
end
