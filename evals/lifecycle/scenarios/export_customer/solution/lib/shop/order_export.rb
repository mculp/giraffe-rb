# frozen_string_literal: true

require_relative "csv_row"

module Shop
  # Orders as CSV, newest first, for the accountant's spreadsheet.
  class OrderExport
    COLUMNS = %w[number placed_on total_cents].freeze
    HEADER = [*COLUMNS, "customer"].freeze

    def initialize(orders)
      @orders = orders
    end

    def to_csv
      [HEADER, *rows].map { |row| "#{CsvRow.encode(row)}\n" }.join
    end

    private

    attr_reader :orders

    # A guest's order has no customer (docs/orders.md).
    def rows = newest_first.map { |order| [*order.fetch_values(*COLUMNS), CsvRow.text(order["customer"])] }
    def newest_first = orders.sort_by { |order| order.fetch("placed_on") }.reverse
  end
end
