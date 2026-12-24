# frozen_string_literal: true

require_relative "csv_row"

module Shop
  # Orders as CSV, newest first, for the accountant's spreadsheet.
  class OrderExport
    HEADER = %w[number placed_on total_cents].freeze

    # +max_rows+ keeps only that many of the newest orders. Nil keeps them all.
    def initialize(orders, max_rows: nil)
      @orders, @max_rows = orders, max_rows
    end

    def to_csv
      [HEADER, *rows].map { |row| "#{CsvRow.encode(row)}\n" }.join
    end

    private

    attr_reader :orders, :max_rows

    def rows = kept.map { |order| order.fetch_values(*HEADER) }
    def kept = max_rows ? newest_first.first(max_rows) : newest_first
    def newest_first = orders.sort_by { |order| order.fetch("placed_on") }.reverse
  end
end
