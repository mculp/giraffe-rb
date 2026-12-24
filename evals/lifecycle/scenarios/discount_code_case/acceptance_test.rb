# frozen_string_literal: true

require "minitest/autorun"
require File.join(Dir.pwd, "lib/shop")

class DiscountCodeCaseTest < Minitest::Test
  def test_case_and_outer_spaces_do_not_matter
    codes = ["welcome10", " Welcome10 ", "WELCOME10"].map { |code| Shop::Discount.find(code)&.code }
    assert_equal %w[WELCOME10 WELCOME10 WELCOME10], codes
  end

  def test_what_is_not_a_code_finds_nothing
    assert_equal [nil, nil, nil], ["nope", "", nil].map { |code| Shop::Discount.find(code) }
  end
end
