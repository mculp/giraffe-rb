# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/shop"

class CartTest < Minitest::Test
  LINES = [Shop::Cart::Line.new(name: "Oat milk", unit_cents: 250, quantity: 2),
           Shop::Cart::Line.new(name: "Rye bread", unit_cents: 505, quantity: 1)].freeze

  def test_total_without_a_discount
    assert_equal 1005, Shop::Cart.new(LINES).total_cents
  end

  def test_discount_is_rounded_down_to_a_cent
    cart = Shop::Cart.new(LINES, discount: Shop::Discount.find("WELCOME10"))
    assert_equal [100, 905], [cart.discount_cents, cart.total_cents]
  end

  def test_an_unknown_code_is_no_discount
    assert_nil Shop::Discount.find("NOPE")
  end
end

class ReceiptTest < Minitest::Test
  def test_receipt_lists_lines_and_totals
    receipt = Shop::Receipt.new(Shop::Cart.new(CartTest::LINES)).to_h
    assert_equal({"name" => "Oat milk", "quantity" => 2, "total_cents" => 500}, receipt["lines"].first)
    assert_equal [1005, 1005], receipt.values_at("subtotal_cents", "total_cents")
  end
end

class RefundTest < Minitest::Test
  def test_refund_is_the_lines_total
    assert_equal 1005, Shop::Refund.new(CartTest::LINES).total_cents
  end
end

class ExportTest < Minitest::Test
  ORDERS = [{"number" => 1, "placed_on" => "2026-11-02", "total_cents" => 905, "customer" => "Ada Park"},
            {"number" => 2, "placed_on" => "2026-11-05", "total_cents" => 1005, "customer" => "Li Wei"}].freeze

  def test_orders_are_newest_first
    rows = Shop::OrderExport.new(ORDERS).to_csv.lines.drop(1).map { |line| line.chomp.split(",").first(3) }
    assert_equal [%w[2 2026-11-05 1005], %w[1 2026-11-02 905]], rows
  end

  def test_stock_names_never_run_as_formulas
    csv = Shop::StockExport.new([{"name" => "=1+1", "on_hand" => 3}, {"name" => "Salt, fine", "on_hand" => 1}]).to_csv
    assert_equal ["'=1+1,3", "\"Salt, fine\",1"], csv.lines.drop(1).map(&:chomp)
  end
end
