# frozen_string_literal: true

module Shop
  # What the till prints and the apps show. See docs/api.md before you change a key.
  class Receipt
    def initialize(cart)
      @cart = cart
    end

    def to_h = lines_and_totals.merge(discount)

    private

    attr_reader :cart

    def lines_and_totals
      {"lines" => cart.lines.map { |line| line_to_h(line) }, "subtotal_cents" => cart.subtotal_cents, "total_cents" => cart.total_cents}
    end

    def discount
      return {} unless cart.discount
      {"discount" => {"code" => cart.discount.code, "amount_cents" => cart.discount_cents}}
    end

    def line_to_h(line)
      {"name" => line.name, "quantity" => line.quantity, "total_cents" => line.total_cents}
    end
  end
end
