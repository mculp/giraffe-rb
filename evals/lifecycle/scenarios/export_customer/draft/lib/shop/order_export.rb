# frozen_string_literal: true

require_relative "csv_row"

module Shop
  # Orders as CSV, newest first, for the accountant's spreadsheet.
  class OrderExport
    HEADER = %w[number placed_on total_cents customer].freeze

    def initialize(orders)
      @orders = orders
    end

    def to_csv
      [HEADER, *rows].map { |row| "#{CsvRow.encode(row)}\n" }.join
    end

    private

    attr_reader :orders

    def rows = newest_first.map { |order| order.fetch_values(*HEADER) }
    def newest_first = orders.sort_by { |order| order.fetch("placed_on") }.reverse
  end
end
