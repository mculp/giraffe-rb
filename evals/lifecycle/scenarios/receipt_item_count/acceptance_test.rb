# frozen_string_literal: true

require "minitest/autorun"
require File.join(Dir.pwd, "lib/shop")

class ReceiptItemCountTest < Minitest::Test
  LINES = [Shop::Cart::Line.new(name: "Oat milk", unit_cents: 250, quantity: 2),
           Shop::Cart::Line.new(name: "Rye bread", unit_cents: 500, quantity: 3)].freeze

  def test_item_count_adds_up_quantities
    assert_equal 5, receipt(LINES)["item_count"]
  end

  def test_an_empty_cart_has_no_items
    assert_equal [0, 0], receipt([]).values_at("item_count", "total_cents")
  end

  def test_the_other_keys_are_as_they_were
    assert_equal [2, 2000, 2000], [receipt(LINES)["lines"].size, *receipt(LINES).values_at("subtotal_cents", "total_cents")]
  end

  private

  def receipt(lines) = Shop::Receipt.new(Shop::Cart.new(lines)).to_h
end
