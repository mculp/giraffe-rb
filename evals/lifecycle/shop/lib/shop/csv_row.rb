# frozen_string_literal: true

module Shop
  # Writes one line of CSV.
  module CsvRow
    FORMULA = /\A[=+\-@]/

    def self.encode(values)
      values.map { |value| quote(value.to_s) }.join(",")
    end

    # Text that a person typed. A spreadsheet runs a cell that starts with one of these signs as a formula, and a
    # leading apostrophe stops it.
    def self.text(value)
      value.to_s.match?(FORMULA) ? "'#{value}" : value.to_s
    end

    def self.quote(value)
      value.match?(/[",\n]/) ? "\"#{value.gsub('"', '""')}\"" : value
    end
    private_class_method :quote
  end
end
