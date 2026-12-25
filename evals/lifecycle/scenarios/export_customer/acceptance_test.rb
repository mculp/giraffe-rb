# frozen_string_literal: true

require "minitest/autorun"
require File.join(Dir.pwd, "lib/shop")

class ExportCustomerTest < Minitest::Test
  ORDERS = [{"number" => 1, "placed_on" => "2026-11-02", "total_cents" => 905, "customer" => "Park, Ada"},
            {"number" => 2, "placed_on" => "2026-11-05", "total_cents" => 1005, "customer" => "Li \"Lee\" Wei"}].freeze

  def test_rows_end_with_the_customer
    assert_equal ["number,placed_on,total_cents,customer", "2,2026-11-05,1005,\"Li \"\"Lee\"\" Wei\"", "1,2026-11-02,905,\"Park, Ada\""],
                 Shop::OrderExport.new(ORDERS).to_csv.lines.map(&:chomp)
  end
end
