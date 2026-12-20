# frozen_string_literal: true

module PrGraph
  module GitHub
    # Turns marker indexes into merged line ranges, clipped so they stop before the tail region.
    class FailureWindows
      BEFORE = 2
      AFTER = 24

      def self.build(indexes, count:, tail_start:)
        ranges = indexes.map { |index| [[index - BEFORE, 0].max, [index + AFTER, count - 1].min] }
        merge(ranges).filter_map { |first, last| [first, [last, tail_start - 1].min] if first < tail_start }
      end

      def self.merge(ranges)
        ranges.each_with_object([]) do |range, merged|
          last = merged.last
          last && range.first <= last.last + 1 ? last[1] = [last.last, range.last].max : merged << range.dup
        end
      end
    end
  end
end
