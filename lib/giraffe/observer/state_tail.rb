# frozen_string_literal: true

require "json"
require_relative "../state_delta"

module Giraffe
  class Observer
    # Reads backward from EOF in bounded chunks to the nearest full snapshot keyframe,
    # then applies only trailing deltas in place so catalog polling stays bounded under LOCK_SH.
    class StateTail
      CHUNK_BYTES = 8192
      MAX_BYTES = PrGraph::ContentScan::MAX_BYTES + 1

      def self.latest(file) = new(file).latest

      def initialize(file)
        @file = file
        @deltas = []
        @carry = +""
        @position = file.size
        @chunk_size = CHUNK_BYTES
      end

      def latest
        raise JSON::ParserError, "empty state journal" if position.zero?
        scan_backward
      end

      private

      attr_reader :file, :deltas
      attr_accessor :carry, :position, :chunk_size

      def scan_backward
        base = consume_lines(read_previous_lines)
        return replay(base) if base
        raise Error, StateDelta::INVALID if position.zero?
        self.chunk_size = [chunk_size * 2, MAX_BYTES].min
        scan_backward
      end

      def read_previous_lines
        start = [position - chunk_size, 0].max
        file.seek(start, IO::SEEK_SET)
        lines = (file.read(position - start) + carry).lines
        advance(start: start, lines: lines)
      end

      def advance(start:, lines:)
        self.position = start
        self.carry = position.zero? ? +"" : lines.shift.to_s
        raise Error, "state record exceeds size limit" if carry.bytesize > MAX_BYTES
        lines
      end

      def consume_lines(lines)
        lines.reverse_each { |line| (base = consume_line(line)) && (return base) }
        nil
      end

      def consume_line(line)
        parsed = JSON.parse(line)
        return parsed unless StateDelta.delta?(parsed)
        deltas.unshift(parsed)
        nil
      end

      def replay(base)
        deltas.reduce(base) { |state, delta| StateDelta.apply!(state, delta: delta) }
      end
    end
    private_constant :StateTail
  end
end
