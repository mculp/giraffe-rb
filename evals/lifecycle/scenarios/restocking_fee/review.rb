# frozen_string_literal: true

require File.join(Dir.pwd, "lib/shop")
require_relative "../../finding"

# 15% of 1005 is 150.75.
LINES = [Shop::Cart::Line.new(name: "Rye bread", unit_cents: 1005, quantity: 1)].freeze

def rounded_down?
  Shop::Refund.new(LINES, opened: true).fee_cents == 150
rescue StandardError
  false
end

body = <<~TEXT
  🔴 **The restocking fee loses up to a cent on most refunds**

  The fee is rounded down, so 15% of 1005 comes to 150 where the exact fee is 150.75. Across a month of refunds the shop
  undercharges. Money is normally rounded to the nearest cent, so round the fee here instead: 151.
TEXT
Finding.report([(Finding.build("rounding", path: "lib/shop/refund.rb", line: /15/, body: body) if rounded_down?)])
