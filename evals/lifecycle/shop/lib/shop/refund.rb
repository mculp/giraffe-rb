# frozen_string_literal: true

module Shop
  # What a customer gets back for the lines they return.
  class Refund
    def initialize(lines)
      @lines = lines
    end

    def total_cents = lines.sum(&:total_cents)

    private

    attr_reader :lines
  end
end
