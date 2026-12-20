# frozen_string_literal: true

require_relative "log_line"

module PrGraph
  module GitHub
    # Finds the indexes of lines that signal a failing test or lint run, never passing or zero-failure lines.
    class FailureMarkers
      PATTERN = Regexp.union(
        /\A\d+\) (?:Failure|Error):/, /\AExpected\b/, /Minitest::Assertion/, /\AFAILED:/, /\AFAIL /,
        /\A--- FAIL:/, /\AFailures:/, %r{Failure/Error:}, /\A● /, /Traceback \(most recent call last\):/,
        /panicked at /, /:\d+:in .*Error\)/, /\AOffenses:/, /:\d+:\d+: [CEWFR]:/,
        /\b[1-9]\d* (?:failures?|errors?)\b/
      )
      HEADER = /\A== (.+)\z/
      FAILED = /\AFAILED: (.+)\z/

      def self.indexes(lines)
        new(lines.map { |line| LogLine.normalize(line) }).indexes
      end

      def initialize(normalized)
        @normalized = normalized
      end

      def indexes
        (hits + headers).uniq.sort
      end

      private

      attr_reader :normalized

      def hits
        normalized.each_index.select { |index| normalized[index].match?(PATTERN) }
      end

      def headers
        seen = {}
        normalized.each_with_index.filter_map { |line, index| header_for(line, index: index, seen: seen) }
      end

      def header_for(line, index:, seen:)
        name = line[HEADER, 1]
        return (seen[name] = index) && nil if name
        seen[line[FAILED, 1]]
      end
    end
  end
end
