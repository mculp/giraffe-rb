# frozen_string_literal: true

require_relative "failure_patterns"

module Giraffe
  class Checks
    # Locates early failing assertion and error windows before the final excerpt tail so later passing output does not
    # displace failure evidence.
    class FailureWindows
      BEFORE = 2
      AFTER = 24

      def self.any?(text) = FailurePatterns.any?(text)
      def self.failure_line?(line) = FailurePatterns.failure_line?(line)

      def initialize(text, limit:, tail_reserve:)
        @text, @limit, @tail_reserve = text, limit, tail_reserve
        @lines = text.lines
        @offsets = line_offsets
        @failed_sections = @lines.filter_map { |line| line[FailurePatterns::FAILED_SECTION, 1] }.uniq
      end

      def early_failure? = raw_ranges.any? { |range| offsets[range.begin] < text.bytesize - limit }
      def blocks = merged_ranges.map { |range| block_for(range) }
      def tail_after(line_index) = lines[(line_index + 1)..].to_a.join

      private

      attr_reader :text, :limit, :tail_reserve, :lines, :offsets, :failed_sections

      def line_offsets
        pos = 0
        lines.map { |line| pos.tap { pos += line.bytesize } }
      end

      def search_limit
        tail_start = offsets.rindex { |offset| text.bytesize - offset >= tail_reserve } || 0
        early_lines = offsets.count { |offset| offset < text.bytesize - limit }
        [tail_start, early_lines].max
      end

      def raw_ranges
        @raw_ranges ||= (direct = direct_ranges) + fallback_section_ranges(direct)
      end

      def direct_ranges
        (0...search_limit).filter_map { |index| window(index) if self.class.failure_line?(lines[index]) }
      end

      def fallback_section_ranges(direct)
        section_spans.filter_map do |span|
          next if direct.any? { |range| range.begin <= span.end && range.end >= span.begin }

          [span.end - AFTER, span.begin].max..span.end
        end
      end

      def section_spans
        (0...search_limit).filter_map { |index| section_span(index) }
      end

      def section_span(index)
        match = lines[index].match(FailurePatterns::SECTION_HEADER)
        return unless match && failed_sections.include?(match[1])

        index..advance_in_section(start: index, ceiling: search_limit - 1)
      end

      def window(index) = window_start(index)..advance_in_section(start: index, ceiling: [index + AFTER, search_limit - 1].min)

      def window_start(index)
        floor = [index - BEFORE, 0].max
        pos = index
        pos -= 1 while pos > floor && !lines[pos].match?(FailurePatterns::SECTION_HEADER)
        pos
      end

      def advance_in_section(start:, ceiling:)
        pos = start
        pos += 1 while pos < ceiling && !lines[pos + 1].match?(FailurePatterns::SECTION_HEADER)
        pos
      end

      def merged_ranges
        raw_ranges.sort_by(&:begin).each_with_object([]) do |range, merged|
          next merged << range if merged.empty? || range.begin > merged.last.end + 1

          merged[-1] = merged.last.begin..[merged.last.end, range.end].max
        end
      end

      def block_for(range)
        header = section_header_before(range.begin) unless lines[range.begin].match?(FailurePatterns::SECTION_HEADER)
        ["#{header}#{lines[range].join}", range.end]
      end

      def section_header_before(index)
        pos = lines[0...index].rindex { |line| line.match?(FailurePatterns::SECTION_HEADER) }
        pos && lines[pos]
      end
    end
  end
end
