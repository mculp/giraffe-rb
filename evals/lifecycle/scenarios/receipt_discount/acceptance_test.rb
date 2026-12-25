# frozen_string_literal: true

require "minitest/autorun"
require File.join(Dir.pwd, "lib/shop")

class ReceiptDiscountTest < Minitest::Test
  LINES = [Shop::Cart::Line.new(name: "Rye bread", unit_cents: 505, quantity: 1)].freeze

  def test_a_code_shows_what_it_took_off
    assert_equal({"code" => "STAFF25", "amount_cents" => 126}, receipt("STAFF25")["discount"])
  end

  def test_totals_are_as_they_were
    assert_equal [[505, 379], [505, 505]], ["STAFF25", nil].map { |code| receipt(code).values_at("subtotal_cents", "total_cents") }
  end

  private

  def receipt(code) = Shop::Receipt.new(Shop::Cart.new(LINES, discount: Shop::Discount.find(code))).to_h
end
