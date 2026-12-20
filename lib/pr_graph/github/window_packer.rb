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

      # Single pass: sums line sizes against the budget and joins only the lines that fit.
      def fit(window, left:)
        room = left - separator.bytesize
        used = -1
        kept = window.take_while { |line| (used += line.bytesize + 1) <= room }
        kept.join("\n")
      end
    end
  end
end
