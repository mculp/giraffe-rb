# frozen_string_literal: true

module Giraffe
  module Eval
    # A Markdown table of +rows+, each a hash keyed by the column names.
    module MarkdownTable
      def self.of(columns, rows:)
        lines = [columns, columns.map { "---" }] + rows.map { |row| columns.map { |column| cell(row[column]) } }
        lines.map { |cells| "| #{cells.join(' | ')} |" }.join("\n")
      end

      # One line, and nothing that could end a cell.
      def self.cell(value)
        value.nil? ? "-" : value.to_s.gsub(/\s+/, " ").gsub("|", "\\|")
      end
      private_class_method :cell
    end
  end
end
