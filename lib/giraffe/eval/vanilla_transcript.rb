# frozen_string_literal: true

require "json"
require_relative "claude_stream_parser"
require_relative "codex_stream_parser"

module Giraffe
  module Eval
    # Dispatches Claude stream-json or Codex exec JSONL parsing to the matching parser object.
    class VanillaTranscript
      Spec = Data.define(:runner, :model, :allowance, :repo_dir)

      def self.parse_file(path, spec:)
        lines = File.file?(path) ? File.readlines(path, encoding: Encoding::UTF_8) : []
        new(lines, spec: spec)
      end

      def initialize(lines, spec:)
        @spec = spec
        @events = parse_lines(lines)
      end

      def metrics = parser.metrics
      def trace = parser.trace

      private

      attr_reader :events, :spec

      def parser
        @parser ||= (spec.runner == "codex" ? CodexStreamParser : ClaudeStreamParser).new(events, spec: spec)
      end

      def parse_lines(lines)
        lines.filter_map { |line| parse_line(line) }
      end

      def parse_line(line)
        parsed = JSON.parse(line.to_s)
        parsed if parsed.is_a?(Hash)
      rescue JSON::ParserError
        nil
      end
    end
  end
end
