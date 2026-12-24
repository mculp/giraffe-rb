# frozen_string_literal: true

require "minitest/autorun"
require File.join(Dir.pwd, "lib/shop")

class RestockingFeeTest < Minitest::Test
  LINES = [Shop::Cart::Line.new(name: "Rye bread", unit_cents: 1005, quantity: 1)].freeze

  def test_the_fee_for_opened_goods_is_rounded_down
    refund = Shop::Refund.new(LINES, opened: true)
    assert_equal [150, 855], [refund.fee_cents, refund.total_cents]
  end

  def test_unopened_goods_have_no_fee
    refund = Shop::Refund.new(LINES)
    assert_equal [0, 1005], [refund.fee_cents, refund.total_cents]
  end
end
