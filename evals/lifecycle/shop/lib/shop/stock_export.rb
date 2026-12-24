# frozen_string_literal: true

require_relative "csv_row"

module Shop
  # The stock list as CSV, for the buyers' spreadsheet.
  class StockExport
    HEADER = %w[name on_hand].freeze

    def initialize(items)
      @items = items
    end

    def to_csv
      rows = items.map { |item| [CsvRow.text(item.fetch("name")), item.fetch("on_hand")] }
      [HEADER, *rows].map { |row| "#{CsvRow.encode(row)}\n" }.join
    end

    private

    attr_reader :items
  end
end
