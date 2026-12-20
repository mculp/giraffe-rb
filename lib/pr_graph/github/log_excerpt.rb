# frozen_string_literal: true

require_relative "failure_markers"
require_relative "failure_windows"
require_relative "window_packer"

module PrGraph
  module GitHub
    # Builds an oversized-log excerpt: bounded failure windows, a separator, then a UTF-8-safe tail. Takes text that
    # is already redacted and stripped; returns nil when no failure marker is found or nothing useful fits.
    class LogExcerpt
      TAIL_CAP = 3_000

      def self.build(text, max_bytes:, marker:)
        new(marker: marker, max_bytes: max_bytes, text: text).build
      end

      def initialize(marker:, max_bytes:, text:)
        @max_bytes, @text = max_bytes, text
        @separator = "\n#{marker}"
      end

      def build
        return if indexes.empty?
        packed = WindowPacker.pack(windows, budget: max_bytes - tail.bytesize, lines: lines, separator: separator)
        compose(packed)
      end

      private

      attr_reader :text, :max_bytes, :separator

      def compose(packed)
        return if packed.empty?
        result = (packed + [tail]).join(separator)
        result if result.bytesize <= max_bytes && result.valid_encoding?
      end

      def lines
        @lines ||= text.lines(chomp: true)
      end

      def indexes
        @indexes ||= FailureMarkers.indexes(lines)
      end

      def windows
        FailureWindows.build(indexes, count: lines.size, tail_start: tail_start)
      end

      def tail
        @tail ||= text.byteslice(-tail_budget, tail_budget).to_s.scrub("")
      end

      def tail_budget
        [max_bytes / 4, TAIL_CAP].min
      end

      def tail_start
        offset = text.bytesize - tail_budget
        ends = lines.each_with_object([]) { |line, sums| sums << (sums.last || 0) + line.bytesize + 1 }
        ends.index { |finish| finish > offset } || lines.size
      end
    end
  end
end
