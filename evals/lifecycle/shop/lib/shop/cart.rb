# frozen_string_literal: true

module Shop
  # The lines a customer is buying. Every amount is a whole number of cents.
  class Cart
    Line = Data.define(:name, :unit_cents, :quantity) do
      def total_cents = unit_cents * quantity
    end

    attr_reader :lines, :discount

    def initialize(lines, discount: nil)
      @lines, @discount = lines, discount
    end

    def subtotal_cents = lines.sum(&:total_cents)
    def discount_cents = discount ? discount.amount_off(subtotal_cents) : 0
    def total_cents = subtotal_cents - discount_cents
  end
end
