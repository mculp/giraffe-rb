# frozen_string_literal: true

module PrGraph
  module GitHub
    # Packs whole lines of each window, in order, into a byte budget that includes the separator after each window.
    class WindowPacker
      def self.pack(ranges, budget:, lines:, separator:)
        new(budget: budget, lines: lines, separator: separator).pack(ranges)
      end

      def initialize(budget:, lines:, separator:)
        @budget, @lines, @separator = budget, lines, separator
      end

      def pack(ranges)
        left = budget
        ranges.filter_map do |range|
          text = fit(lines[range.first..range.last], left: left)
          (left -= text.bytesize + separator.bytesize) && text unless text.empty?
        end
      end

      private

      attr_reader :budget, :lines, :separator

      def fit(window, left:)
        window.each_index.reverse_each do |count|
          text = window[0..count].join("\n")
          return text if text.bytesize + separator.bytesize <= left
        end
        ""
      end
    end
  end
end
