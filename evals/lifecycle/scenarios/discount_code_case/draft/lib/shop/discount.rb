# frozen_string_literal: true

module Shop
  # A code from a leaflet, and the share of the subtotal it takes off.
  class Discount
    PERCENT = {"WELCOME10" => 10, "STAFF25" => 25}.freeze

    # The discount for a code as a customer typed it, or nil when there is none.
    def self.find(code)
      name = code.to_s.strip.upcase
      percent = PERCENT[name]
      new(name, percent: percent) if percent
    end

    attr_reader :code, :percent

    def initialize(code, percent:)
      @code, @percent = code, percent
    end

    def amount_off(cents) = cents * percent / 100
  end
end
