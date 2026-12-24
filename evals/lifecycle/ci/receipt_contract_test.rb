# frozen_string_literal: true

require "json"
require "minitest/autorun"
require File.join(Dir.pwd, "lib/shop")

# How the installed mobile app reads a receipt. It is strict: a missing key fails, and null means "does not apply".
class ReceiptContractTest < Minitest::Test
  LINES = [Shop::Cart::Line.new(name: "Oat milk", unit_cents: 250, quantity: 2)].freeze

  def test_every_receipt_has_a_discount_key
    assert_includes receipt(nil).keys, "discount", "MobileApp::Receipt.parse: missing key `discount` on a cart without a code"
    assert_nil receipt(nil)["discount"], "MobileApp::Receipt.parse: `discount` must be null when no code applies"
  end

  def test_a_discount_is_its_code_and_a_whole_number_of_cents
    assert_equal({"code" => "WELCOME10", "amount_cents" => 50}, receipt("WELCOME10")["discount"])
  end

  private

  def receipt(code)
    cart = Shop::Cart.new(LINES, discount: Shop::Discount.find(code))
    JSON.parse(JSON.generate(Shop::Receipt.new(cart).to_h))
  end
end
