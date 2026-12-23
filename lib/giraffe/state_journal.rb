# frozen_string_literal: true

require "json"
require_relative "state_delta"

module Giraffe
  # Incrementally reads and caches lines by file offset to avoid replaying the journal on each append.
  class StateJournal
    Position = Data.define(:device, :inode, :offset, :mtime_nsec) do
      def self.at(stat, offset:) = new(stat.dev, stat.ino, offset, stat.mtime.nsec)
      def same_file?(stat) = inode == stat.ino && device == stat.dev
      def unchanged?(stat) = same_file?(stat) && offset == stat.size && mtime_nsec == stat.mtime.nsec

      def rewritten?(stat)
        !same_file?(stat) || stat.size < offset || (stat.size == offset && mtime_nsec != stat.mtime.nsec)
      end
    end

    def initialize
      @rows = []
      @position = Position.new(nil, nil, 0, nil)
    end

    def read(file)
      stat = file.stat
      return rows.dup if position.unchanged?(stat)
      reset if position.rewritten?(stat)
      read_from_offset(file, stat: stat)
      rows.dup
    end

    def record(file, row:)
      rows << Marshal.load(Marshal.dump(row))
      stat = file.stat
      @position = Position.at(stat, offset: stat.size)
    end

    private

    attr_reader :rows, :position

    def reset
      @rows = []
      @position = Position.new(nil, nil, 0, nil)
    end

    def read_from_offset(file, stat:)
      file.seek(position.offset, IO::SEEK_SET)
      added = file.each_line.map { |line| JSON.parse(line) }
      rows.concat(StateDelta.decode_rows(added, base: rows.last))
      @position = Position.at(stat, offset: file.pos)
    end
  end
end
